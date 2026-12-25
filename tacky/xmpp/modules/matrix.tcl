# tacky_matrix - Olm and Megolm for one account's chats, the device side of
# https://ns.another.im/megolm/0 (docs/protocol/megolm-0.md): between XMPP
# accounts with no gateway (a 1:1 chat or a members-only, non-anonymous
# room turned to Megolm, a MUX channel in Megolm mode), and with Matrix
# users and rooms through a Matrix gateway (megolm-0 10). The XMPP side of
# tacky::xmpp::matrix (tacky/xmpp/matrix.tcl, the protocol in Tcl) and
# tacky::xmpp::megolm (tacky/xmpp/megolm.tcl, the rules that need no XMPP)
# over tacky::olm (vodozemac's Olm, Megolm, SAS and Ed25519). libtacky names
# no gateway: a chat is a gateway's Matrix chat when the domain of its JID
# advertises https://ns.another.im/megolm/0 and the identity gateway/matrix
# in its disco#info (the first one the server lists, pinned, 10.1).
#
# The courier model. Every private key -- the Olm account, the Olm sessions,
# the Megolm sessions, the cross-signing seeds -- lives on this device only,
# in the account's store (module_state rows of module `matrix`, the main
# tier). The device's public keys are items of the account's PEP node
# (megolm-0 2), its one-time keys are claimed through the server or a
# claim service the server lists (4); a
# gateway only translates and holds no key. One device per installation:
# its id computed from the account, the resource and the identity key
# (1.2).
#
# Megolm chats are ordinary chats: archived, synced, searched and backed up
# as any chat; their rows carry `encryption matrix` and `sender_fp` the
# sending device's Ed25519 key. Room events ride on <message> both ways
# (<event xmlns='https://ns.another.im/megolm/0'/>, 6), so carbons give our
# other devices our sends and the account's archive keeps the ciphertext;
# what is addressed to one device rides on <message> too (<to-device/> to
# the account's bare JID, 3), filed in the inbox and worked through in
# order. The protocol before it, matrix-e2e/0 (registration, key upload
# and the gateway's queue by iq), is neither spoken nor read (11).
#
# Public API (wire methods; schema module `matrix`):
#   state -jid            -> MatrixChatState
#   set_encrypted -jid    <encryption/>; a new DM is created encrypted
#   members -jid          -> list of MatrixMember
#   devices -mxid         -> list of MatrixDevice
#   trust -mxid -device -trust verified|unverified|blocked   (notify)
#   verify_user -mxid ?-device?  -> MatrixSas (to-device, or in the DM)
#   sas_accept|sas_match|sas_mismatch|sas_cancel -txn
#   own_keys              -> MatrixOwnKeys
#   reset_cross_signing   new master/self/user keys, uploaded and re-sealed
#   request_keys -jid     m.room_key_request again for the chat's pending sessions
#   pull -event State|Sas|Members ?-jid?
#   backup_status|backup_enable|backup_disable|backup_recovery_key|backup_restore
#                         the server-side key backup: matrixbackup.tcl's (since 1.3.0)
# Events: matrix <State> -jid -encrypted -attention, <Sas> -txn -mxid
# -device -stage -emoji -decimal -reason, <Members> -jid, <KeyChanged>
# -mxid -device, <DecryptFailed> -jid -reason -code ?-withheld? -text, <NewDevice> -mxid
# -device, <OwnKeysReady>, <CrossSigning> -state, <MegolmOffer> -jid -sender
# (a Megolm message in a chat whose OMEMO is on, since 1.3.0), <KeyWithheld>
# -jid -mxid -devices (unverified devices of a verified user, since 1.3.0).
#
# Internal (client.tcl's message chain, muc.tcl, message.tcl, messagestore,
# chatlist.tcl, backup.tcl):
#   OnMessage STANZA        1 when the stanza is the gateway's to this module
#                           (an <event/> opened and handed on, a <sent/>)
#   decryptRoom ROOM STANZA a room's groupchat stanza, opened ("" for none)
#   decryptForwarded NODE ?TS?  an archived stanza, opened
#   Sealed NODE             1 when the node carries a Matrix event to open
#   Routes CHAT             1 when `message send` goes through Send
#   Send / Resend / Edit / Retract / React
#   SendFile / RetryUpload   message send_file and retry_upload on an
#                           encrypted Matrix chat (the Matrix EncryptedFile:
#                           AES-256-CTR under a fresh key, the ciphertext on
#                           the account's upload service under an mxc the
#                           gateway mints, the key inside the Megolm event)
#   FetchFile URL CMD       file.tcl's download of an mxc:// url: the
#                           gateway's re-hosted copy (<media-fetch/>)
#   OpenFile PART KEY IV SHA256   the fetched ciphertext checked against
#                           its hash and decrypted: the plaintext, which
#                           file.tcl keeps at rest as the mode says
#   senderUntrusted FROM FP whether a row's sending device is not trusted
#   entryOf CHAT            ChatEntry.matrix, "" on a chat that is none
#   IsMatrix CHAT           1 for a chat through a Matrix gateway
#   GatewayHas DOMAIN F     the gateway advertises feature F (matrixrtc.tcl
#                           asks for https://ns.another.im/matrix-rtc/0); a MatrixRTC
#                           call key out of Olm goes to matrixrtc OnKey, a
#                           ring or decline out of Megolm to OnRoomEvent
#   OnSetting KEY VALUE     matrix_e2e_enabled
#   Advertised              1 while on and a Matrix gateway is pinned or found
#                           (matrixrtc.tcl: MatrixRTC's feature follows it)
#
# Storage (module_state, module `matrix`, one row per key, text dicts):
#   account               {device_id mxid gw registered fb_prev_at retired ...}
#   olm_account           the Olm account's pickle (bytes)
#   olm/<curve>/<sid>     an Olm session {pickle mxid device last_used}
#   megolm_out/<room>     our outbound session {pickle sid created count shared}
#   megolm_in/<room>/<sid> an inbound session {pickle sender_key ed25519 mxid
#                         device forwarded seen alts}, alts the same session id
#                         from other devices {curve {pickle sender_key ...}}
#   room/<room>           {jid direct encrypted algorithm rotation_period_ms
#                         rotation_period_msgs members power version redact
#                         powers fetched_at}, powers {mxid level} and redact
#                         the level a redaction of another's event needs
#                         ("" from a gateway that does not say)
#   user/<mxid>           {stream_id master self verified fetched_at}
#   device/<mxid>/<dev>   {keys curve25519 ed25519 signed_by_ssk trust
#                         verified_by first_seen last_used name}
#   devgone/<mxid>/<dev>  a device the gateway stopped listing: {ed25519
#                         curve25519 trust verified_by first_seen last_used}
#   pending/<room>/<sid>  the placeholders waiting for that session's key
#                         {events requested_at tries request_id sender_key
#                         withheld}
#   asked/<dev>/<room>/<sid>  when a device of our own that is not verified
#                         asked for that session's key (KeepAsked)
#   job/<oid>             a correction, a reaction or a retraction of ours
#                         that has not gone yet {chat job} (Enqueue)
#   refiled               1 once the lines an older version left waiting for
#                         nothing were filed as pending again (Refile), or
#                         when they are to be looked for again (ms)
#   react/<event>         the reactions to an event {mxid {key evid ...}}
#   reactev/<evid>        a reaction event {target mxid key attrs kids ns fp}
#   xsign                 the cross-signing seeds {master self user ts}
#   xsign_verified/<mxid> the master keys we verified {master signed ts}
#   inbox/<seq>           a to-device message taken and not yet processed
#                         {tag sender at xml}
#   seq                   the newest inbox seq taken
#   pool                  the one-time-key pool (megolm-0 4.1): {service
#                         server|JID|"" asked 0|1 had JID|"" sent
#                         {ms count ...} used {pub ...} left 0|1}, the
#                         claim service
#                         last chosen, whether it (a listed one) ever
#                         answered us, the listed one whose pool this is or
#                         was until it is replaced, the keys published
#                         in the last day, those a pre-key message used whose
#                         item is not known to be gone, and whether the
#                         pool was taken off the node because no service
#                         takes from it (PoolLeave)
#   live                  {pub {ms asker} ...}: the one-time keys live claims
#                         were answered with and no message used yet, of the
#                         last day (megolm-0 4.2); asker a hash of the JID
# A backup carries device/, user/ and xsign_verified/ only (backup.tcl).
# The seeds (with the key backup's key, matrixbackup.tcl) and the master
# keys we verified are kept in step with the account's other devices
# through the sync store (sync.tcl): keys matrix-secrets in its secret tier
# and matrix-verified/<mxid> in its verified tier (docs/protocol/sync-0.md
# 7.4), since 1.4.0. The 1.3.10 nodes (matrix-secrets/0, matrix-verified/0)
# are read once to move them in, then never again (MoveOrSync).
#
# Rules kept:
#   1. A row is never deleted: a redaction retracts it with its content kept
#      as a revision (messagestore applyRetractAt), ours sends <redact/>.
#      A forwarded redaction is applied only from the row's sender or a
#      member at the room's redact level per its last <room-info/> (asked
#      again when stale; AUDIT2 L4/B18).
#   2. A placeholder (Message.unreadable matrix_key) waits for its key and is
#      decrypted in place (<Edited>) when an m.room_key or an own verified
#      device's m.forwarded_room_key brings it.
#   3. The sender of a Megolm event is the device whose Olm session brought
#      the room key (the trusted-session rule); the event's own sender_key
#      and device_id are not trusted (sender_key only picks among the
#      bindings of one session id, never re-bound).
#   7. An <event/> with a gateway's attributes (an id, a room), a <sent/>
#      and a u%srv@ mapping are honoured only from the account's gateway
#      (FromGateway: the one pinned, or a domain our server's items or the
#      roster's transports name whose disco#info says so); an event naming
#      neither is one between XMPP accounts (megolm-0 10.1).
#   4. Room keys go to every device of every member, ours included, except
#      blocked ones (withheld m.blacklisted) and, once the user verified a
#      member (a master key, or any device of theirs), that member's
#      devices not verified (withheld m.unverified, told <KeyWithheld>),
#      as OMEMO trusts nobody blind after a verification; a forwarded key is taken only
#      from an own verified device, and a key request is answered only to one.
#   5. A to-device message is taken (stored in the inbox) before it is
#      processed; a digest of its sender, type, txn, device and body
#      deduplicates a redelivery (tdseen).
#   6. With matrix_e2e_enabled 0 megolm/0 is not advertised and a claim
#      asked of this device is answered service-unavailable. Unset is 1
#      since 1.3.0 (0 in 1.2). megolm/0 needs no gateway; what is a Matrix
#      gateway's (its chats, MatrixRTC's feature in our caps, the key
#      backup) waits until one is found through the server's items (the
#      search walk every connect makes anyway) or, only when the server
#      lists none, the roster's transports (one disco#info each, shared
#      through `disco ask` for the session), or was pinned before
#      (Advertised).

namespace eval ::tacky::xmpp::client::matrix {
    # megolm/0 (docs/protocol/megolm-0.md). The protocol before it,
    # matrix-e2e/0, is neither spoken nor read (megolm-0 §11).
    variable NS https://ns.another.im/megolm/0
    # The node of an account's keys and the namespace of everything else:
    # the same name (kept apart where the code means the node).
    variable NSM https://ns.another.im/megolm/0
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
    # A replaced fallback key is kept this long for late pre-key messages.
    variable FALLBACK_KEEP_MS 86400000
    # A key request per session at most this often.
    variable KEYREQ_MS 600000
    # Device lists older than this are asked again before a send.
    variable QUERY_MAX_AGE_MS 3600000
    variable QUERY_PAGE 50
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
    # The account's gateway counts as gone by an error that may pass once it
    # says so in another session this long after the first (PinAnswer).
    variable GW_GONE_MS 600000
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
    variable QuerySeq 0
    variable QueryState
    array set QueryState {}
}

tacky::type tacky_matrix {
    option -client -readonly yes

    variable client
    variable store
    variable accountId
    # 1 when tacky::olm loaded: without it the module is inert.
    variable Crypto 0
    # module_state key -> its value (a text dict), the whole module's rows.
    variable St
    # Indexes over St's keys, kept by PutOp, DelOp and Load (St's only
    # writers), so that one user's devices, one curve's Olm sessions or one
    # room's sessions are not a glob over every row of the state (10^4 to
    # 10^6 of them) per lookup (Keys, and the reverse lookups below):
    #   Ns     NS -> {KEY 1} for every key NS/... (`Keys NS/*`)
    #   Sub    NS/PREFIX -> {KEY 1} for the namespaces of SubNs: KEY
    #          under every PREFIX of its rest that a "/" ends, so a device
    #          id or session id holding a slash is found as a glob found it
    #          (`Keys NS/PREFIX/*`)
    #   Ed, Curve   a device/ row's ed25519 / curve25519 key -> {KEY 1}
    #   EdGone      a devgone/ row's ed25519 key -> {KEY 1}
    #   Bind   the OMEMO device a devx/ row is bound to, as "MXID DEVICE" ->
    #          {KEY 1} (BoundMegolm: asked for every device of every trust
    #          list, and on an account of forty the scan over them all was
    #          most of a sign-in)
    #   Sfx    a megolm_in/ key's last part (after its last "/") -> {KEY 1}
    #          (RoomOfSession)
    variable Ns {}
    variable Sub {}
    variable Ed {}
    variable Curve {}
    variable EdGone {}
    variable Bind {}
    variable Sfx {}
    typevariable SubNs {device devgone devx olm megolm_in pending asked}
    # The Olm account's handle, "" until made or read.
    variable Acc ""
    # gateway domain -> 1 (speaks the protocol, gateway/matrix) | 0 | asked
    variable Gw
    # bare chat JID (no ?join) -> room id
    variable JidRoom
    # chat -> queue of send jobs, and 1 while one is being worked on
    variable SendQ
    variable SendBusy
    # txn -> {s SAS-STATE mxid M device D transport T chat C}
    variable Sas
    # 1 between <Ready> and <Disconnect>
    variable Live 0
    # 1 while <keys-upload> is out (one at a time), and 1 when the device
    # keys should go up again after it
    variable Uploading 0
    variable UploadAgain 0
    # megolm/0: our item's publish in flight, and one more wanted after it;
    # user ids whose node's event waits for idle; the claims in flight
    # (token -> {left out cmd}); the domains that answered no claim service
    # this session; asker -> the times of its live claims of the last minute.
    variable Publishing 0
    variable PublishAgain 0
    variable NodeDue {}
    variable ClaimSeq 0
    variable ClaimWait {}
    variable NoClaim {}
    variable ClaimsBy {}
    variable ClaimsAll {}
    # 1 once GatewayKnown ran this session.
    variable GwSettled 0
    # 1 when the account's gateway was first pinned by this process.
    variable GwNew 0
    variable PoolLeft 0
    variable PoolOk 1
    # 1 while the pool is being filled to OTK_TARGET (it fell under
    # OTK_LOW); the pause before the next few keys.
    variable PoolFilling 0
    variable PoolTimer ""
    # The session's claim service (megolm-0 §4.1): whether our server's
    # disco#info has the feature ("" until it answered), the listed entity
    # that would be it and 1 once the walk that finds it is in, 1 while the
    # domain is asked, 1 once chosen, and the choice (`server`, a JID, "").
    variable OwnClaim ""
    variable ListedClaim ""
    variable ClaimWalked 0
    variable ClaimAsking 0
    variable ClaimChosen 0
    variable ClaimAt ""
    # Our pool as this session knows it: 1 once read, its keys (key id
    # without the algorithm -> public key), those retracted this session;
    # and the session's number, which an answer from the last one lacks.
    variable PoolSeen 0
    variable PoolKeys {}
    variable PoolGone {}
    variable PoolGen 0
    # Other domains' listed claim services: domain -> {jid J|"" until MS};
    # the lookups running, domain -> {id wait late jids state timer}.
    variable ListedAt {}
    variable ListedWalk {}
    variable ListedSeq 0
    # 1 once our own user's keys were asked this connection, 2 once answered
    variable OwnQueried 0
    # The wait for the account's seeds (MaybeBootstrap): its timer; 1 once
    # it ran out with no seeds (kept over a reconnect, cleared by seeds);
    # the cross-signing word last told (<CrossSigning>).
    variable XsignTimer ""
    variable XsignLost 0
    variable XsignTold ""
    # The legacy lists (pte_seal sync -legacy 1) while this device has not
    # moved them into the sync store ("" once moved, or with no pte_seal).
    variable SecretsList ""
    variable VerifiedList ""
    # secrets|verified -> 1: the old node asked for this session (MoveOrSync);
    # and -> 1 once that read was answered (OldRead), not an error.
    variable OldAsked {}
    variable OldOk {}
    # gateway items in processing order (inbox keys), and 1 while one runs
    variable Working 0
    variable TickTimer ""
    # The Matrix call driver (matrixcall.tcl), "" on a client with no calls.
    variable Driver ""
    # domain -> 1 when the gateway carries calls (https://ns.another.im/megolm/0#calls).
    variable GwCalls
    # domain -> the features of a gateway that speaks the protocol (its
    # disco#info or the services walk), for GatewayHas.
    variable GwFeat
    # The Matrix gateways the account's server lists (its disco#items, as
    # the services walk of this session found them, in its order), and 1
    # once that walk has answered this session: a roster transport may be
    # the gateway only when the walk listed none (the Fable review of r13,
    # H3; ChooseGateway).
    variable ServerGw {}
    variable Walked 0
    # 1 once this session logged the pinned gateway against the server's.
    variable PinWarned 0
    # The `after` ids still to run (Later), cancelled with the module.
    variable Afters {}
    # token -> a value a callback needs that holds a secret (a room key,
    # a message's job, a file's key): callbacks carry the token, as their
    # arguments are written into a trace whole (Hold, Take, Via).
    variable Held {}
    variable HeldSeq 0
    # The server-side key backup (matrixbackup.tcl, since 1.3.0), which
    # hears of every inbound session stored.
    variable Backup ""

    constructor args {
        $self configurelist $args
        package require tacky::xmpp::matrix
        package require tacky::xmpp::megolm
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        set St [dict create]
        set Gw [dict create]
        set JidRoom [dict create]
        set SendQ [dict create]
        set SendBusy [dict create]
        set Sas [dict create]
        set GwCalls [dict create]
        set GwFeat [dict create]
        # No Olm in the build (protocols.mk WITH_OLM, since 1.3.0, or no binding
        # to be had): the module is inert, Enabled 0 whatever the setting.
        set Crypto [expr {[::tacky::core::build::has olm] && ![catch {package require tacky::olm}]}]
        $self Load
        set Backup [tacky_matrixbackup %AUTO% -client $client -matrix $self]
        $self HealStamps
        if {[$client has calls]} {
            set Driver [tacky_matrixcall %AUTO% -client $client -matrix $self]
            $client calls AddDriver matrix $Driver Matrix
        }
        set ns $::tacky::xmpp::client::matrix::NS
        $client iq handler get $::tacky::xmpp::client::matrix::NSM [mymethod OnNativeIq]
        $client pubsub handler $::tacky::xmpp::client::matrix::NSM -allowed [mymethod NotifyFrom] \
            [mymethod OnNodeEvent]
        $client pubsub old $::tacky::xmpp::client::matrix::NSM hand
        $client bus subscribe $self muc:<MembersChanged> [mymethod OnMucMembers]
        $client bus subscribe $self muc:<RoomInfo> [mymethod OnMucRoomInfo]
        $client bus subscribe $self pubsub:<OwnInfo> [mymethod OnOwnInfo]
        # Our OMEMO identity is up (after ours at a first connect): the
        # item gets its binding (megolm-0 §8.3; nothing goes out when it
        # has it already).
        foreach ev {omemo:<SelfReady> omemo:<IdentityReady>} {
            $client bus subscribe $self $ev [mymethod OnOmemoReady]
        }
        $client bus subscribe $self omemo:<TrustChanged> [mymethod OnOmemoTrustEvent]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self search:<Services> [mymethod OnServices]
        $client bus subscribe $self muc:<Joined> [mymethod OnRoomJoined]
        # A Matrix room's joins and leaves reach the device as MUC presence
        # (the gateway forwards m.room.member in DMs only): the members are
        # asked again at the next send, and a leave rotates (AUDIT-B B5).
        foreach ev {<Presence> <Unavailable> <Kicked> <Banned>} {
            $client bus subscribe $self muc:$ev [mymethod OnRoomPresence $ev]
        }
        $self Advertise
        # The seeds are the account's Matrix identity: in the sync store's
        # secret tier, signed by and sealed to our own devices the user
        # verified alone, never one blind trust takes (AUDIT-B B7; a single
        # device keeps them until another is verified); the users we
        # verified in its verified tier (docs/protocol/sync-0.md 7.4).
        if {![catch {$client sync tier secret} T]} {
            $T watch matrix-secrets [mymethod OnSecretsEntry]
            [$client sync tier verified] watch matrix-verified/ [mymethod OnVerifiedEntry]
            $client bus subscribe $self sync:<Settled> [mymethod OnSyncSettled]
        }
        # Their 1.3.10 nodes, read once to move them in (sync-0.md 7.5).
        if {![$self MovedAlready matrix-secrets]} {
            catch {
                set SecretsList [$client pte_seal sync matrix-secrets -legacy 1 \
                    -node $::tacky::xmpp::client::matrix::NS_SECRETS \
                    -what "Matrix cross-signing keys" -list "the Matrix cross-signing keys" \
                    -signer verified -recipients verified -stamp [mymethod SecretsTs] \
                    -apply [mymethod ApplySecrets] -ahead [mymethod OldRead secrets] \
                    -settled [mymethod OldSettled secrets] -unread [mymethod OldSettled secrets]]
            }
        }
        if {![$self MovedAlready matrix-verified]} {
            catch {
                set VerifiedList [$client pte_seal sync matrix-verified -legacy 1 \
                    -node $::tacky::xmpp::client::matrix::NS_VERIFIED \
                    -what "verified Matrix users" -list "the verified Matrix users" \
                    -signer verified -stamp [mymethod VerifiedTs] \
                    -apply [mymethod ApplyVerified] -ahead [mymethod OldRead verified] \
                    -settled [mymethod OldSettled verified] -unread [mymethod OldSettled verified]]
            }
        }
    }

    destructor {
        catch {$client iq unhandler get $::tacky::xmpp::client::matrix::NSM}
        catch {$client bus unsubscribe $self}
        if {$Driver ne ""} {
            catch {$client calls RemoveDriver matrix}
            catch {$Driver destroy}
        }
        catch {$Backup destroy}
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer }
        if {$XsignTimer ne ""} { tacky::clock after cancel $XsignTimer }
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer }
        if {$RefileTimer ne ""} { tacky::clock after cancel $RefileTimer }
        $self ListedStop
        foreach id $Afters { tacky::clock after cancel $id }
        dict for {chat w} $NativeWaits {
            if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        }
        dict for {txn s} $Sas { catch {::tacky::xmpp::matrix::sas free [dict get $s s]} }
        if {$Acc ne ""} { catch {::tacky::olm account free $Acc} }
    }

    # =====================================================================
    # Persistence
    # =====================================================================

    method Load {} {
        set rows {}
        catch {set rows [$store module_prefix $accountId $::tacky::xmpp::client::matrix::MODULE]}
        foreach {k v} $rows {
            if {$k eq "olm_account"} continue
            if {[catch {encoding convertfrom utf-8 $v} text]} continue
            dict set St $k $text
        }
        # The indexes, as IndexKey and IndexDevice would make them, inline
        # (a method call per row was most of a large state's load), each
        # bucket appended to as a list: it is made a dict when first used.
        dict for {k v} $St {
            set i [string first / $k]
            if {$i < 0} continue
            set ns [string range $k 0 $i-1]
            dict lappend Ns $ns $k 1
            if {$ns ni $SubNs} continue
            set p $i
            while {[set p [string first / $k $p+1]] >= 0} {
                dict lappend Sub [string range $k 0 $p-1] $k 1
            }
            if {$ns eq "device"} {
                if {![catch {dict get $v ed25519} pub]} { dict lappend Ed $pub $k 1 }
                if {![catch {dict get $v curve25519} pub]} { dict lappend Curve $pub $k 1 }
            } elseif {$ns eq "devgone"} {
                if {![catch {dict get $v ed25519} pub]} { dict lappend EdGone $pub $k 1 }
            } elseif {$ns eq "devx"} {
                if {[set b [BindKey $k $v]] ne ""} { dict lappend Bind $b $k 1 }
            } elseif {$ns eq "megolm_in"} {
                dict lappend Sfx [string range $k [string last / $k]+1 end] $k 1
                # (Only a record with a forward in it has the words.)
                if {[string first "forwarded 1" $v] >= 0} {
                    foreach a [list $v {*}[dict values [dict getdef $v alts {}]]] { $self NoteUnowned $a }
                }
            }
        }
        dict for {k v} $St {
            if {[string match room/* $k] && ![catch {dict get $v jid} j] && $j ne ""
                    && ![dict getdef $v alt 0]} {
                dict set JidRoom $j [string range $k 5 end]
            }
        }
        if {$Crypto} {
            set bytes ""
            catch {set bytes [$store module_get $accountId $::tacky::xmpp::client::matrix::MODULE olm_account]}
            if {$bytes ne "" && [catch {::tacky::olm account from_bytes $bytes} Acc]} {
                jlog warn "matrix: the stored Olm account does not open; a new device will be registered"
                set Acc ""
            }
        }
    }

    # SCRIPT (a method and its arguments) once the event loop is idle, its
    # id kept so the module's end cancels it.
    method Later {args} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after idle [list {*}[mymethod {*}$args]]]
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
    # Callbacks by token: METHOD called with the held value in place of
    # TOK (after CHAT for Via).
    method Via {method chat tok args} { $self $method $chat [$self Take $tok] {*}$args }
    method ViaFirst {method tok args} { $self $method [$self Take $tok] {*}$args }

    method Get {key {default ""}} { dict getdef $St $key $default }
    method Has {key} { dict exists $St $key }

    # The ops that write KEY (or delete it, value "" with -delete).
    method PutOp {key value} {
        if {[dict exists $St $key]} {
            $self IndexDevice $key [dict get $St $key] 0
        } else {
            $self IndexKey $key 1
        }
        if {[string match device/* $key]} {
            if {[dict getdef [$self Get $key] trust ""] ne [dict getdef $value trust ""]} { incr TrustSerial }
            $self NoteVerified $key $value
        }
        dict set St $key $value
        $self IndexDevice $key $value 1
        ::tacky::core::storage::op_module_put_text $accountId $::tacky::xmpp::client::matrix::MODULE $key $value
    }
    method DelOp {key} {
        if {[dict exists $St $key]} {
            if {[string match device/* $key]} { incr TrustSerial }
            $self IndexDevice $key [dict get $St $key] 0
            $self IndexKey $key 0
        }
        dict unset St $key
        ::tacky::core::storage::op_module_delete $accountId $::tacky::xmpp::client::matrix::MODULE $key
    }

    # A device/ row KEY about to be VALUE: another device of ours that
    # becomes verified, by whatever road, is told (OwnVerified) once the
    # row stands.
    method NoteVerified {key value} {
        if {[dict getdef $value trust ""] ne "verified" || [dict getdef [$self Get $key] trust ""] eq "verified"} return
        set me [$self OwnMxid]
        if {$me eq "" || ![string equal -length [string length device/$me/] device/$me/ $key]} return
        set dev [string range $key [string length device/$me/] end]
        if {$dev ne [$self OwnDevice]} { $self Later OwnVerified $dev [tacky::clock milliseconds] }
    }

    # KEY into (ON 1) or out of (0) the key indexes Ns, Sub and Sfx.
    method IndexKey {key on} {
        set i [string first / $key]
        if {$i < 0} return
        set ns [string range $key 0 $i-1]
        Mark Ns [list $ns] $key $on
        if {$ns in $SubNs} {
            set p $i
            while {[set p [string first / $key $p+1]] >= 0} {
                Mark Sub [list [string range $key 0 $p-1]] $key $on
            }
        }
        if {$ns eq "megolm_in"} {
            Mark Sfx [list [string range $key [string last / $key]+1 end]] $key $on
        }
    }

    # A devx/ row KEY of VALUE by Bind's key, "" when it is bound to none.
    proc BindKey {key value} {
        if {[catch {dict get $value omemo device} od] || $od eq ""} { return "" }
        return "[string range $key 5 [string last / $key]-1] $od"
    }

    # A device/ row KEY of VALUE into (ON 1) or out of (0) Ed and Curve, a
    # devx/ row Bind.
    method IndexDevice {key value on} {
        if {[string match devx/* $key]} {
            if {[set b [BindKey $key $value]] ne ""} { Mark Bind [list $b] $key $on }
            return
        }
        if {[string match devgone/* $key]} {
            if {![catch {dict get $value ed25519} pub]} { Mark EdGone [list $pub] $key $on }
            return
        }
        if {![string match device/* $key]} return
        foreach {f var} {ed25519 Ed curve25519 Curve} {
            if {![catch {dict get $value $f} pub]} { Mark $var [list $pub] $key $on }
        }
    }

    # KEY set in (ON 1) or taken out of (0) the bucket at PATH of the
    # caller's index variable VAR; an emptied bucket goes.
    proc Mark {var path key on} {
        upvar 1 $var idx
        if {$on} {
            dict set idx {*}$path $key 1
        } elseif {[dict exists $idx {*}$path $key]} {
            dict unset idx {*}$path $key
            while {[llength $path] && ![dict size [dict get $idx {*}$path]]} {
                dict unset idx {*}$path
                set path [lrange $path 0 end-1]
            }
        }
    }
    # (With what an Olm message moved, while it is being taken: Along.)
    method Put {key value} {
        $store commit [list {*}$Along [$self PutOp $key $value]]
        set Along {}
    }
    # The ops of the Olm message being taken, not yet committed: its ratchet,
    # and the account whose one-time key it used (OpenOlm). The first row
    # that is put takes them with it.
    variable Along {}
    method Del {key} { $store commit [list [$self DelOp $key]] }
    method AccountOp {} {
        ::tacky::core::storage::op_module_put $accountId $::tacky::xmpp::client::matrix::MODULE \
            olm_account [::tacky::olm account to_bytes $Acc]
    }
    method SaveAccount {args} {
        set ops [list [$self AccountOp]]
        foreach {k v} $args { lappend ops [$self PutOp $k $v] }
        $store commit $ops
    }
    # The keys of St matching the glob PATTERN, sorted. NS/* and
    # NS/PREFIX/* (a namespace of SubNs) with no glob character in NS or
    # PREFIX are read off the indexes; any other pattern is filtered by
    # `dict keys` itself, over the whole state.
    method Keys {pattern} {
        if {[string range $pattern end-1 end] eq "/*"} {
            set body [string range $pattern 0 end-2]
            if {![regexp {[][*?\\]} $body]} {
                set i [string first / $body]
                if {$i < 0} {
                    return [lsort [dict keys [dict getdef $Ns $body {}]]]
                }
                if {[string range $body 0 $i-1] in $SubNs} {
                    return [lsort [dict keys [dict getdef $Sub $body {}]]]
                }
            }
        }
        lsort [dict keys $St $pattern]
    }
    # How many keys NS/... St holds (Ns), for a count with no list.
    method KeyCount {ns} {
        dict size [dict getdef $Ns $ns {}]
    }

    # The `account` row's field F.
    method A {f {default ""}} { dict getdef [$self Get account] $f $default }
    method SetA {args} {
        set a [$self Get account]
        foreach {k v} $args { dict set a $k $v }
        $self Put account $a
    }

    # =====================================================================
    # Settings and predicates
    # =====================================================================

    method Enabled {} {
        if {!$Crypto} { return 0 }
        set v ""
        catch {set v [tacky_setting_get $client matrix_e2e_enabled 1]}
        expr {$v ne "0"}
    }

    # What makes a 1:1 chat a Matrix one, for a list asking of every chat
    # (chatlist.tcl Facts): the gateways' domains and the bare JIDs of the
    # rooms known, each -> 1. A chat whose domain and JID are neither has no
    # `entryOf` and is not `Callable`.
    method Holds {} {
        if {![$self Enabled]} { return {} }
        set out [dict map {j r} $JidRoom { string cat 1 }]
        dict for {d v} $Gw { if {$v eq "1"} { dict set out $d 1 } }
        if {[$self A gw] ne "" && ![catch {jid norm [$self A gw]} g]} { dict set out $g 1 }
        return $out
    }

    # Whether the account has a Matrix gateway: the one pinned to it, or
    # one found this run whose disco#info says so.
    method HasGateway {} {
        if {[$self A gw] ne ""} { return 1 }
        dict for {d v} $Gw { if {$v eq "1"} { return 1 } }
        return 0
    }

    # Whether the account's Matrix gateway counts: on, and one pinned or
    # found (megolm/0 itself is in our caps without one, Advertise).
    # MatrixRTC's feature follows (matrixrtc Advertise).
    method Advertised {} { expr {[$self Enabled] && [$self HasGateway]} }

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
        catch {$client matrixrtc Advertise}
    }

    # The account's own gateway: the one pinned to it, else the one
    # ChooseGateway would take; "" for none yet.
    method OwnGateway {} {
        if {[$self A gw] ne ""} {
            if {[catch {jid norm [$self A gw]} g]} { return "" }
            return $g
        }
        if {![$self Advertised]} { return "" }
        $self ChooseGateway
    }

    method EncryptDms {} {
        set v ""
        catch {set v [tacky_setting_get $client matrix_encrypt_dms 1]}
        expr {$v ne "0"}
    }

    method OnSetting {key value} {
        if {$key ne "matrix_e2e_enabled"} return
        $self Advertise
        if {[$self Enabled] && $Live} { $self Start }
    }

    proc Bare {chat} {
        regsub {\?join$} $chat {} chat
        return [jid norm [jid bare $chat]]
    }

    # 1 for a chat through a gateway that speaks the protocol.
    method IsMatrix {chat} {
        if {$chat eq "" || [catch {Bare $chat} b] || [string first @ $b] < 0} { return 0 }
        set d [jid domain $b]
        # The account's own gateway is one before any disco answers (a
        # start, a reconnect): what a JID there means must not change with
        # the moment it is asked.
        expr {[dict getdef $Gw $d 0] eq "1"
            || ([$self A gw] ne "" && ![catch {jid norm [$self A gw]} g] && $g eq $d)}
    }

    # Whether ROOM is known to be one between XMPP accounts, of which the key
    # backup says nothing to a homeserver: its row says so, or, with no row
    # yet (its first key comes before its first line), its id is the one
    # megolm-0 §5 gives the chat with SENDER, who brought the key, a room we
    # are in, or, for a key of our own devices', the chat with a contact or
    # another whose address we know. Any other counts as a Matrix one.
    method XmppRoom {room {sender ""}} {
        set r [$self Get room/$room]
        if {$r ne ""} { return [string is true -strict [dict getdef $r native 0]] }
        if {[dict exists $XmppIds $room]} { return 1 }
        # (Our ids are 43 characters and a domain.)
        if {![regexp {^![A-Za-z0-9_-]{43}:} $room]} { return 0 }
        set jid [if {$sender ne "" && $sender ne [$self OwnMxid]} {$self JidOf $sender}]
        set is [expr {$jid ne "" && ![$self IsMatrix $jid]
            && [::tacky::xmpp::megolm::dm_room_id [$client bare] $jid] eq $room}]
        if {!$is && ![catch {$client muc rooms} rooms]} {
            foreach rj $rooms {
                if {![$self IsMatrix $rj] && [::tacky::xmpp::megolm::room_id [Bare $rj]] eq $room} { set is 1; break }
            }
        }
        if {!$is && $jid eq ""} { set is [dict exists [$self ChatIds] $room] }
        if {$is} { dict set XmppIds $room 1 }
        return $is
    }
    # The room ids of the 1:1 chats with every contact and every address a
    # jid/ row names, each -> 1; reckoned again when there are others.
    method ChatIds {} {
        set jids {}
        catch { foreach it [$client roster get] { lappend jids [dict getdef $it jid ""] } }
        foreach k [$self Keys jid/*] { lappend jids [$self Get $k] }
        lassign $ChatIdsOf of ids
        if {$of eq $jids} { return $ids }
        set me [$client bare]
        set ids [dict create]
        foreach jid [lsort -unique $jids] {
            if {[catch {Bare $jid} b] || [string first @ $b] < 0 || $b eq $me || [$self IsMatrix $b]} continue
            dict set ids [::tacky::xmpp::megolm::dm_room_id $me $b] 1
        }
        set ChatIdsOf [list $jids $ids]
        return $ids
    }
    variable ChatIdsOf {}
    # Room ids found to be XMPP rooms' with no row of theirs here -> 1.
    variable XmppIds {}

    # How many of the sessions here are the backup's to hold.
    method BackupSessions {} {
        set n [$self KeyCount megolm_in]
        foreach k [$self Keys room/*] {
            if {[$self XmppRoom [string range $k 5 end]]} {
                incr n -[dict size [dict getdef $Sub megolm_in/[string range $k 5 end] {}]]
            }
        }
        return $n
    }

    # A room's JID on the gateway (!id%srv or #alias%srv), as against a user's.
    proc RoomShaped {bare} {
        expr {[string index $bare 0] in {! #}}
    }

    # Whether room ROOM may be CHAT's: unknown yet, or known as this chat's
    # (a room's !id and #alias JIDs on one gateway are one room's).
    method RoomIsChats {room chat} {
        set jid [dict getdef [$self Get room/$room] jid ""]
        set b [Bare $chat]
        if {$jid eq "" || $jid eq $b} { return 1 }
        expr {[RoomShaped $jid] && [RoomShaped $b] && [jid domain $jid] eq [jid domain $b]}
    }

    method OwnMxid {} { $self A mxid }
    method OwnDevice {} { $self A device_id }

    # Whether `message send` on the chat goes through Send: the room is known
    # to be encrypted, or the chat is a DM with no room yet that we would
    # create encrypted (matrix_encrypt_dms).
    method Routes {chat} {
        if {![$self Enabled]} { return 0 }
        if {![$self IsMatrix $chat]} { return [expr {[$self IsMegolm $chat] || [$self SealedElsewhere $chat]}] }
        set b [Bare $chat]
        set room [dict getdef $JidRoom $b ""]
        if {$room ne ""} {
            set r [$self Get room/$room]
            # (Another room than the encrypted one we knew: the send is the
            # queue's all the same, which refuses it, Plain.)
            if {$r ne ""} { return [expr {[$self RoomSealed $room $b] || [$self ChatWasEncrypted $b]}] }
            # A room known only by the Megolm session of a carbon of ours
            # (Open: our own event names no room) has no row yet: it is
            # encrypted, which a session in it says. Until 1.3.0 such a
            # chat counted as plain, and a device that had read our other
            # device's sends alone wrote into it in the clear.
            if {[llength [$self Keys megolm_in/$room/*]]} { return 1 }
        }
        # Known by its lines alone (its room's row is not here).
        if {[$self ChatWasEncrypted $b]} { return 1 }
        if {[string match {*\?join} $chat] || [RoomShaped $b]} { return 0 }
        return [$self EncryptDms]
    }

    # Whether CHAT, which is neither the gateway's nor a Megolm chat between
    # XMPP accounts, is known here encrypted through a gateway: by its room's
    # row, or by lines of it where its JID is one a gateway makes (u%srv,
    # !id%srv, #alias%srv); or is at a
    # gateway that was the account's (GatewayMoves). The queue
    # takes what is sent there, and refuses it (Plan).
    method SealedElsewhere {chat} {
        if {[catch {Bare $chat} b]} { return 0 }
        if {[$self AtFormerGateway $b]} { return 1 }
        set r [$self Get room/[dict getdef $JidRoom $b ""]]
        if {$r ne ""} { return [expr {![string is true -strict [dict getdef $r native 0]] && [$self ChatWasEncrypted $b]}] }
        if {!([RoomShaped $b] && [string first % $b] > 0) && [JidMxid $b] eq ""} { return 0 }
        $self ChatWasEncrypted $b
    }

    # Whether ROOM of the bare JID B is encrypted: its row says so, or, in a
    # gateway's chat, lines here do (LinesSealed), which the row then says too.
    # A room's encryption never goes off (Matrix has no such event), so what
    # was read or written sealed outweighs a row that names none, whoever
    # wrote that. Lines that another encrypted room of B explains make this
    # one no encrypted room: a send into it is refused, not sealed to whom
    # it names.
    method RoomSealed {room b} {
        set r [$self Get room/$room]
        if {[dict getdef $r encrypted 0]} { return 1 }
        if {$r eq "" || [dict getdef $r native 0] || [dict getdef $LinesKnown $b 1] eq "0"} { return 0 }
        foreach k [$self Keys room/*] {
            set o [$self Get $k]
            if {[dict getdef $o jid ""] eq $b && [dict getdef $o encrypted 0]} { return 0 }
        }
        switch -- [$self LinesSealed $b] {
            0 { return 0 }
            unknown { return 1 }
        }
        dict set r encrypted 1
        dict set r algorithm $::tacky::xmpp::client::matrix::MEGOLM
        $self Put room/$room $r
        return 1
    }
    # bare JID -> 0: no sealed line of the chat is here (LinesSealed); 1: a
    # Megolm event of it has come (OpenMegolm), its row stored or about to be.
    variable LinesKnown {}

    # Whether the store holds a Megolm line of the bare JID B, read, waiting
    # for its key, or ours: 1, 0, or `unknown` where the store cannot say,
    # which is no word for a chat in the clear.
    method LinesSealed {b} {
        if {[dict exists $LinesKnown $b]} { return [dict get $LinesKnown $b] }
        foreach chat [list $b $b?join] {
            if {[catch {$client message messagestore wasEncrypted $chat matrix} is]} { return unknown }
            if {$is} { return 1 }
        }
        dict set LinesKnown $b 0
        return 0
    }

    # Whether the store says that the chat is encrypted, whatever this build
    # can do (message.tcl MegolmShut): its room's row, or a Megolm session of
    # that room.
    method KeptSealed {chat} {
        if {[catch {Bare $chat} b]} { return 0 }
        set room [dict getdef $JidRoom $b ""]
        if {$room eq ""} { return 0 }
        expr {[string is true -strict [dict getdef [$self Get room/$room] encrypted 0]]
            || [llength [$self Keys megolm_in/$room/*]]}
    }

    # =====================================================================
    # Connection and discovery
    # =====================================================================

    method OnReady {args} {
        set Live 1
        set Aside [dict create]
        set OwnQueried 0
        set OldAsked {}
        set Uploading 0
        set SendBusy [dict create]
        set Fresh [dict create]
        set ServerGw {}
        set Walked 0
        set PinWarned 0
        set Publishing 0
        set PublishAgain 0
        set GwSettled 0
        set NodeDue [dict create]
        set ClaimWait [dict create]
        set NoClaim [dict create]
        $self ListedStop
        incr PoolGen
        # What the last session was to do for its pool: a link the session
        # makes again by itself says no <Disconnect>, which cancels it.
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer }
        set PoolTimer ""
        set PoolFilling 0
        set OwnClaim ""
        set ListedClaim ""
        set ClaimWalked 0
        set ClaimAsking 0
        set ClaimChosen 0
        set ClaimAt ""
        set PoolSeen 0
        set PoolKeys [dict create]
        set PoolGone [dict create]
        if {![$self Enabled]} return
        $self StartNative
        # The domains to ask: the account's pinned gateway and the
        # roster's transports (our server's items come as <Services>). A
        # gateway is only one of these whose disco#info says so, never a
        # domain merely seen in an <event/> or named by a chat we keep
        # (AUDIT-B B8: a stranger's domain could be registered with, and its
        # <room-info/> answers rewrote real rooms).
        set ask {}
        if {[$self A gw] ne ""} { lappend ask [$self A gw] }
        foreach d [$self Transports] { if {![$self AtFormerGateway $d]} { lappend ask $d } }
        foreach d [lsort -unique $ask] {
            if {[dict getdef $Gw $d ""] ne "1"} { $self Disco $d }
        }
        $self Start
    }

    # The server's services, as the search module's walk found them (the
    # same walk every <Ready> starts): a gateway/matrix among them with the
    # feature is a Matrix gateway.
    method OnServices {args} {
        set Walked 1
        set ServerGw {}
        # The claim service the server lists (megolm-0 §4.1; ChooseClaim).
        set ListedClaim [lindex [::tacky::xmpp::megolm::claim_order [lmap svc [dict getdef $args -services {}] {
            if {$::tacky::xmpp::megolm::F_CLAIM ni [dict getdef $svc features {}]
                || [catch {jid norm [dict get $svc jid]} j]} continue
            set j
        }]] 0]
        set ClaimWalked 1
        $self ChooseClaim
        foreach svc [dict getdef $args -services {}] {
            set feat [expr {$::tacky::xmpp::client::matrix::NS in [dict getdef $svc features {}]}]
            set ident 0
            foreach i [dict getdef $svc identities {}] {
                if {[dict getdef $i category ""] eq "gateway" && [dict getdef $i type ""] eq "matrix"} { set ident 1 }
            }
            if {$feat && $ident} {
                lappend ServerGw [jid norm [dict get $svc jid]]
                $self TakeGateway [lindex $ServerGw end] [dict getdef $svc features {}]
            }
        }
        if {[llength $ServerGw]} { $self Advertise }
        # The walk is in: a gateway to register with may be chosen now
        # (the server's, or with none listed a roster transport's).
        $self Start
    }

    # The gateway to register with when the account has none yet: the first
    # the server lists that speaks the protocol; only when the server's
    # walk this session listed none, a roster transport that does (the
    # Fable review of r13, H3: since Matrix is on by default, any bare
    # domain the user was ever subscribed to could otherwise become the
    # account's gateway ahead of the server's and get its keys, to-device
    # messages and backup). "" while there is none (or the walk has not
    # answered).
    method ChooseGateway {} {
        foreach d $ServerGw {
            if {[dict getdef $Gw $d ""] eq "1"} { return $d }
        }
        if {!$Walked || [llength $ServerGw]} { return "" }
        foreach d [$self Transports] {
            if {[catch {jid norm $d} n]} continue
            if {[dict getdef $Gw $n ""] eq "1"} { return $n }
        }
        return ""
    }

    # A Matrix room joined that this device has not heard of: its
    # <room-info/> asked now, so the first message sent into it is Megolm
    # when the room is encrypted (Routes knows a room only from its facts or
    # its events, and an unknown room's message would go the plain way,
    # which the gateway refuses with <not-encrypted/>).
    method OnRoomJoined {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || ![$self Enabled] || ![$self IsMatrix $jid]} return
        if {[dict exists $JidRoom [Bare $jid]]} return
        $self RoomInfo $jid [mymethod OnJoinedRoomInfo $jid]
    }

    method OnJoinedRoomInfo {jid verdict {room ""}} {
        if {$verdict ne "ok"} return
        $self EmitState [Bare $jid]
    }

    # An occupant of a Matrix room came, changed or went: the room's
    # <room-info/> is due at the next send; one gone (left, kicked, banned)
    # also ends our outbound session, so what follows is under a key the
    # departed member's devices never get.
    method OnRoomPresence {ev args} {
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || ![$self IsMatrix $jid]} return
        set room [dict getdef $JidRoom [Bare $jid] ""]
        if {$room eq ""} return
        dict unset Fresh $room
        if {$ev ne "<Presence>"} {
            set o [$self Get megolm_out/$room]
            if {$o ne "" && ![dict getdef $o members_changed 0]} {
                dict set o members_changed 1
                $self Put megolm_out/$room $o
            }
        }
        # The members asked again now, once for a burst of presences (a
        # join's roster, a mass leave), so the room's member list follows a
        # join or leave at once (TakeRoomInfo -> MembersMoved emits
        # <Members>), not only at our next send (MG-DV: a Matrix user who
        # joined was missing from the list until then).
        if {$Live && ![dict exists $MembersDue $room]} {
            dict set MembersDue $room 1
            $self Later RefreshMembers [Bare $jid] $room
        }
    }

    # room id -> 1 while a members refresh is due (OnRoomPresence)
    variable MembersDue {}

    method RefreshMembers {chat room} {
        dict unset MembersDue $room
        # Asked already since the presence (a send's Plan): nothing more.
        if {!$Live || [dict exists $Fresh $room] || [dict exists $InfoOut $chat]} return
        $self RoomInfo $chat [myproc Ignore]
    }

    method OnDisconnect {args} {
        set Live 0
        set SendBusy [dict create]
        # A parked send is still the head of its queue: planned again at
        # the next <Ready> (Pump), its wait started afresh.
        dict for {chat w} $NativeWaits {
            if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        }
        set NativeWaits {}
        set InfoOut {}
        set GwJingles {}
        set MembersDue {}
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer; set TickTimer "" }
        if {$XsignTimer ne ""} { tacky::clock after cancel $XsignTimer; set XsignTimer "" }
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer; set PoolTimer "" }
        set PoolFilling 0
        if {$RefileTimer ne ""} { tacky::clock after cancel $RefileTimer; set RefileTimer "" }
        $self ListedStop
    }

    # The lookups of other domains' claim services dropped with the stream
    # their claims went with.
    method ListedStop {} {
        dict for {domain w} $ListedWalk {
            if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        }
        set ListedWalk {}
    }

    # The roster's transports we are registered with (subscription to or
    # both, as roster transportUser has it): a domain only at `from`, or none,
    # vouches for nobody and is not asked anything.
    method Transports {} {
        set out {}
        if {[catch {$client roster get} items]} { return {} }
        foreach it $items {
            set j [dict getdef $it jid ""]
            if {$j eq "" || [string first @ $j] >= 0 || [string first / $j] >= 0} continue
            if {[dict getdef $it subscription none] ni {to both}} continue
            lappend out $j
        }
        return $out
    }

    method Disco {domain} {
        if {[dict getdef $Gw $domain ""] eq "asked"} return
        dict set Gw $domain asked
        ::tacky::disco::ask $client $domain [mymethod OnDisco $domain]
    }

    method OnDisco {domain stanza} {
        lassign [GatewayIn $stanza] has feats
        if {$has ne "1"} {
            dict set Gw $domain 0
            dict set GwCalls $domain 0
            dict set GwFeat $domain {}
            return
        }
        $self TakeGateway $domain $feats
        $self Advertise
        $self Start
    }

    # DOMAIN is a Matrix gateway that announces FEATS (its disco#info, asked
    # here or by the services walk): what it carries. Its chats are callable
    # now (or not): their rows say so.
    method TakeGateway {domain feats} {
        dict set Gw $domain 1
        dict set GwFeat $domain $feats
        dict set GwCalls $domain [expr {"$::tacky::xmpp::client::matrix::NS#calls" in $feats}]
        foreach jid [$self ChatsOn $domain] {
            catch {$client chatlist EmitIfChat $jid}
        }
    }

    # The 1:1 chats on DOMAIN this device knows: the rooms' JIDs and the
    # roster's contacts there.
    method ChatsOn {domain} {
        set out {}
        dict for {j r} $JidRoom {
            if {![catch {jid domain $j} d] && $d eq $domain} { lappend out $j }
        }
        catch {
            foreach item [$client roster get] {
                set j [dict get $item jid]
                if {![catch {jid domain $j} d] && $d eq $domain} { lappend out $j }
            }
        }
        lsort -unique $out
    }

    # A call in a Matrix 1:1 chat goes one of two ways. In an encrypted chat
    # it is the m.call.* events inside Megolm (matrixcall.tcl), which a
    # gateway announces with the feature `https://ns.another.im/megolm/0#calls`. In
    # one that is not, it is XEP-0353 and Jingle as with any contact (since
    # 1.5.0), the gateway translating; but a gateway that announces the events
    # and whose user announces no XEP-0353 (disco#info) is one that knows
    # the events alone, and gets them, in the clear as that chat is.

    # Whether CHAT can be rung, for the chat list's `callable`: on a client
    # with the call module and a media backend that carries audio calls, a
    # Matrix 1:1 chat whose gateway announces the events, or, not encrypted,
    # whose user announces calls (Jingles).
    method Callable {chat} {
        if {$Driver eq "" || ![$self IsMatrix $chat]} { return 0 }
        set b [Bare $chat]
        if {[string match {*\?join} $chat] || [RoomShaped $b]} { return 0 }
        if {[catch {::tacky::media capability audioCalls} a] || !$a} { return 0 }
        if {[$self Enabled] && [dict getdef $GwCalls [jid domain $b] 0]} { return 1 }
        if {[$self ChatWasEncrypted $b]} { return 0 }
        expr {[$client caps callable $b] || [$self Jingles $b]}
    }

    # domain -> 1 or 0: its users not in an encrypted chat announce XEP-0353
    # (their disco#info), "" while the first is asked.
    variable GwJingles {}

    # Whether the user of the unencrypted chat B announces calls. The users
    # of a gateway are alike in this, so one is asked for all, and their
    # rows are said again when it answers yes.
    method Jingles {b} {
        set d [jid domain $b]
        if {[dict exists $GwJingles $d]} { return [string is true -strict [dict get $GwJingles $d]] }
        set r [$self Get room/[dict getdef $JidRoom $b ""]]
        if {!$Live || ![$self Enabled] || $r eq "" || ![dict getdef $r direct 0]} { return 0 }
        dict set GwJingles $d ""
        $self Later AskJingles $b
        return 0
    }

    method AskJingles {b} {
        ::tacky::disco::ask $client $b [mymethod OnJingles $b]
    }

    method OnJingles {b stanza} {
        set d [jid domain $b]
        # No answer (a timeout): asked again when a row next asks.
        if {[xsearch $stanza -get @type] ne "result" && [xsearch $stanza error -get @type] ne "cancel"} {
            dict unset GwJingles $d
            return
        }
        set has [AnnouncesJmi $stanza]
        dict set GwJingles $d $has
        if {$has} { foreach jid [$self ChatsOn $d] { catch {$client chatlist EmitIfChat $jid} } }
    }

    proc AnnouncesJmi {stanza} {
        expr {"urn:xmpp:jingle-message:0" in [xsearch $stanza query feature -gather @var]}
    }

    # Whether a call to CHAT is known to have no way: the chat is encrypted
    # and its gateway does not carry the events.
    method CallRefused {chat} {
        set b [Bare $chat]
        expr {[$self ChatWasEncrypted $b]
            && (![$self Enabled] || ![dict getdef $GwCalls [jid domain $b] 0])}
    }

    # The way of a call to CHAT: {*}CMD jingle | event, or {*}CMD "" WHY when
    # there is none; at once when it is known. A chat not known encrypted is
    # asked of the gateway first, as a message to it is (Plan), so that a
    # call never goes in the clear in an encrypted chat.
    method CallWay {chat cmd} {
        set b [Bare $chat]
        set room [dict getdef $JidRoom $b ""]
        if {[$self ChatWasEncrypted $b]} {
            $self CallByEvents $b $cmd
        } elseif {![$self Enabled] || ($room ne ""
                && [tacky::clock milliseconds] - [dict getdef $Fresh $room 0] < 300000)} {
            $self CallInClear $b $cmd
        } else {
            $self RoomInfo $b [mymethod OnCallRoom $b $cmd]
        }
    }

    method OnCallRoom {b cmd verdict {room ""}} {
        if {[$self ChatWasEncrypted $b]} {
            $self CallByEvents $b $cmd
        } elseif {$verdict eq "ok" || ($verdict eq "missing" && ![$self EncryptDms])} {
            $self CallInClear $b $cmd
        } elseif {$verdict eq "missing"} {
            # A chat not begun is begun encrypted, by the first event (PlanRoom).
            $self CallByEvents $b $cmd
        } else {
            {*}$cmd "" "the room: $room"
        }
    }

    method CallByEvents {b cmd} {
        if {[$self Enabled] && [dict getdef $GwCalls [jid domain $b] 0]} { {*}$cmd event; return }
        {*}$cmd "" "the gateway takes no calls in an encrypted chat"
    }

    method CallInClear {b cmd} {
        if {![$self Enabled] || ![dict getdef $GwCalls [jid domain $b] 0] || [$client caps callable $b]} {
            {*}$cmd jingle
            return
        }
        ::tacky::disco::ask $client $b [mymethod OnCallUser $cmd]
    }

    method OnCallUser {cmd stanza} {
        {*}$cmd [expr {[AnnouncesJmi $stanza] ? "jingle" : "event"}]
    }

    # Whether the Matrix gateway at DOMAIN advertises FEATURE (since 1.3.0:
    # https://ns.another.im/matrix-rtc/0, matrixrtc.tcl).
    method GatewayHas {domain feature} {
        if {[catch {jid norm $domain} d]} { return 0 }
        expr {[dict getdef $Gw $d 0] eq "1" && $feature in [dict getdef $GwFeat $d {}]}
    }

    # The call driver's entry (calls.tcl's seam: `matrix Calls Jmi|Jingle|
    # Refused|GatheringDone`).
    method Calls {args} {
        if {$Driver eq ""} { error "matrix calls: this client has no call module" }
        $Driver {*}$args
    }

    # The peer's MXID in a DM: the room's other member when the room is
    # known, else read off the chat's JID, which the gateway makes of the
    # MXID (u%srv@G, megolm-0 §1.1);
    # "" for a JID of no such shape.
    method PeerMxid {chat} {
        set b [Bare $chat]
        set room [dict getdef $JidRoom $b ""]
        if {$room ne ""} {
            set own [$self OwnMxid]
            foreach {m ms} [dict getdef [$self Get room/$room] members {}] {
                if {$m ne $own} { return $m }
            }
        }
        JidMxid $b
    }

    # The MXID a gateway user's bare JID names, "" for a JID of no such shape
    # (megolm-0 §1.1, tacky::xmpp::megolm).
    proc JidMxid {b} { ::tacky::xmpp::megolm::gateway_user_id $b }

    # A room event of the driver's (an m.call.* event): queued to the chat,
    # Megolm-encrypted when the room is, the plain <event/> otherwise.
    method SendEvent {chat etype content} {
        $self Enqueue [Bare $chat] [dict create kind event oid [tacky::clock microseconds] \
            type $etype content $content]
    }

    # An m.call.* event opened (plain or out of Megolm) handed to the call
    # driver; the archive's and a decryption in place are history, not a
    # ring.
    method CallEvent {chat room f etype content stanza ctx} {
        if {$Driver eq "" || $ctx in {archive inplace}} return
        if {[string match {*\?join} $chat]} {
            jlog debug "matrix: a call event in a room ignored (1:1 calls only)"
            return
        }
        $Driver OnEvent [Bare $chat] $room [dict get $f sender] $etype $content $stanza
    }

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
        expr {[$self HasGateway] || [$self Get xsign] ne "" || [llength [$self Keys xsign_verified/*]]
            || [$self KeyCount room] > 0
            || [dict getdef [$self Get user/[$self OwnMxid]] master ""] ne ""
            || [llength [$self Keys device/[$self OwnMxid]/*]] > 1}
    }

    # Registration and the queue, once a gateway is known and the session up.
    method Start {} {
        if {!$Live || ![$self Enabled]} return
        # A gateway only translates (megolm-0 §10): nothing is registered
        # with it and no key is given to it. What is kept is which one is
        # the account's: the one pinned when a chat through it first
        # existed, else the first the server lists.
        set gw [$self A gw]
        if {$gw eq ""} {
            set gw [$self ChooseGateway]
            if {$gw eq ""} return
            # The account's from now on (megolm-0 §10.1): what comes from
            # it is known as a gateway's before any disco answers, at the
            # next start too.
            $self SetA gw $gw
            set GwNew 1
        } elseif {!$PinWarned && $Walked && [llength $ServerGw] && [jid norm $gw] ni $ServerGw} {
            set PinWarned 1
            jlog warn "matrix: the account's Matrix gateway $gw is not the one its server lists ([join $ServerGw {, }]); asked whether it still is one"
            ::tacky::disco::ask $client $gw [mymethod PinAnswer $gw $PoolGen] -fresh 1
        }
        # A gateway speaks Matrix: the account's old lists are moved (InUse).
        $self WantLists
        $self GatewayKnown
        dict for {chat q} $SendQ { $self Pump $chat }
    }

    # What the account's gateway GW, which its server does not list any more,
    # says of itself. The account's gateway moves only when the server lists
    # another and this one says that it is none, or that there is no such
    # server: by an error that may pass (a server just started) not at once
    # but when it says so again in another session. Silence moves nothing.
    method PinAnswer {gw gen stanza} {
        if {$gen != $PoolGen || $gw ne [$self A gw]} return
        set new ""
        foreach d $ServerGw { if {[dict getdef $Gw $d ""] eq "1"} { set new $d; break } }
        if {$new eq "" || $gw in $ServerGw} return
        lassign [GatewayIn $stanza] is
        if {$is eq "1"} {
            if {[$self A gw_gone] ne ""} { $self SetA gw_gone "" }
            return
        }
        if {$is eq ""} {
            if {[lindex [$self ErrorOf $stanza] 0] ni {remote-server-not-found item-not-found service-unavailable gone}} return
            set now [tacky::clock milliseconds]
            set since [$self A gw_gone]
            if {$since eq ""} { $self SetA gw_gone $now; return }
            if {$now - $since < $::tacky::xmpp::client::matrix::GW_GONE_MS} return
        }
        $self GatewayMoves $gw $new
    }

    # {1 FEATURES} for a disco#info answer of a Matrix gateway, 0 for one of
    # anything else, "" for none (an error).
    proc GatewayIn {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} { return {{}} }
        set feats [xsearch $stanza query feature -gather @var]
        set ident 0
        xsearch $stanza query identity -script n {
            if {[xsearch $n -get @category] eq "gateway" && [xsearch $n -get @type] eq "matrix"} { set ident 1 }
        }
        if {!$ident || $::tacky::xmpp::client::matrix::NS ni $feats} { return 0 }
        list 1 $feats
    }

    # The account's gateway is NEW from now on, and OLD never again: an
    # account has one. What the person keeps: every message and key, whom and
    # which devices they verified (all by user id), the key backup's version
    # and key. The chats at OLD stay to be read and take nothing (SealedElsewhere);
    # nothing more is asked of OLD, and the same rooms go on in the chats at
    # NEW. The hosts' rows of both are said again.
    method GatewayMoves {old new} {
        jlog warn "matrix: the account's Matrix gateway is $new from now on; $old is none any more"
        set was [$self ChatsOn $old]
        $self SetA gw $new gw_gone "" gw_old [lsort -unique [concat [lsearch -all -inline -not -exact [$self A gw_old] $new] [list $old]]]
        foreach v {Gw GwCalls GwFeat GwJingles} { dict unset $v $old }
        set ops {}
        foreach k [$self Keys jid/*] {
            if {[$self AtFormerGateway [$self Get $k]]} { lappend ops [$self DelOp $k] }
        }
        # Matrix's room ids are the same at NEW: the rows wait for their chats.
        foreach k [$self Keys room/*] {
            set r [$self Get $k]
            if {[$self AtFormerGateway [dict getdef $r jid ""]]} { lappend ops [$self PutOp $k [dict replace $r jid ""]] }
        }
        if {[llength $ops]} { $store commit $ops }
        foreach jid [dict keys $JidRoom] { if {[$self AtFormerGateway $jid]} { dict unset JidRoom $jid } }
        set GwNew 1
        set GwSettled 0
        foreach jid [concat $was [$self ChatsOn $new]] { catch {$client chatlist EmitIfChat $jid} }
        $self Advertise
        $self Start
    }
    # Whether JID is at a domain that was the account's gateway.
    method AtFormerGateway {jid} {
        set old [$self A gw_old]
        expr {[llength $old] && $jid ne "" && ![catch {jid norm [jid domain $jid]} d] && $d in $old}
    }

    # The account's gateway is known this session (once a session): what
    # was taken before it was -- a chat at its domain read as one between
    # XMPP accounts, from our own copies in the archive at a fresh start,
    # which name no id and no room -- is put right, and the key backup,
    # which waited for a gateway, starts.
    method GatewayKnown {} {
        if {$GwSettled} return
        set GwSettled 1
        if {$GwNew && [catch {$self WaitAfterAll} err]} {
            jlog warn "matrix: the messages read before the gateway was known were not all gone through: $err"
        }
        set ops {}
        foreach k [$self Keys room/*] {
            set r [$self Get $k]
            set jid [dict getdef $r jid ""]
            if {![dict getdef $r native 0] || $jid eq "" || ![$self IsMatrix $jid]} continue
            # megolm-0 §5's id for a chat that is the gateway's: no room of
            # ours. Its row goes (the gateway's <room-info/> names the real
            # one); sessions and placeholders filed under it stay.
            lappend ops [$self DelOp $k]
            if {[dict getdef $JidRoom $jid ""] eq [string range $k 5 end]} { dict unset JidRoom $jid }
            jlog inform "matrix: $jid is a chat at the account's gateway; the room made for it before the gateway was known is dropped"
        }
        if {[llength $ops]} { $store commit $ops }
        # (Whether or not the seeds are here yet: asking what the gateway
        # has needs none, and a gateway with no backup is known so now.)
        catch {$Backup OnOwnKeysReady}
    }

    # What a new device read of the archive before the account's gateway was
    # known (the archive is asked first): the events of its chats and rooms
    # were filed as ones we cannot read, and our own copies as waiting in the
    # room made for the chat. Each waits for its key in its real room now, so
    # that our other devices and the key backup are asked for it.
    method WaitAfterAll {} {
        set ns $::tacky::xmpp::client::matrix::NS
        set rooms [dict create]
        foreach {chat ts raw} [$client message messagestore matrixUnread $ns] {
            if {![$self IsMatrix $chat]} continue
            if {[catch {
                set stanza [::tacky::core::xml::parse $raw]
                set f [$self EventFacts $stanza [EventNode $stanza]]
                set b [::tacky::xmpp::matrix::megolm_body [dict get $f content]]
            }]} continue
            set evid [dict get $f id]
            set room [dict get $f room]
            if {$evid eq "" || $room eq "" || ![$self RoomIsChats $room $chat]} continue
            if {[$client message messagestore matrixWaits $chat $ts $ns $::tacky::xmpp::client::matrix::PLACEHOLDER] eq ""} continue
            dict set rooms [Bare $chat] $room
            # The row was filed under its stanza's id: found by the event's too.
            set id [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
            if {$id eq ""} { set id [xsearch $stanza -get @id] }
            if {$id ne $evid} { catch {$client message messagestore addAlias $chat $evid $id} }
            $self WaitFor $room [dict get $b session_id] $chat $evid [dict get $b sender_key]
            $client message EmitMessagePatch $chat $ts
        }
        foreach k [$self Keys room/*] {
            set r [$self Get $k]
            set jid [dict getdef $r jid ""]
            if {![dict getdef $r native 0] || $jid eq "" || ![$self IsMatrix $jid]} continue
            set was [string range $k 5 end]
            foreach pk [$self Keys pending/$was/*] {
                set p [$self Get $pk]
                $self Del $pk
                foreach e [dict getdef $p events {}] {
                    $self WaitFor [dict getdef $rooms $jid ""] [string range $pk [string length pending/$was/] end] \
                        {*}$e [dict getdef $p sender_key ""]
                }
            }
        }
    }

    # The placeholder EVID in CHAT opened when its session is here, else
    # waiting for it.
    method WaitFor {room sid chat evid senderKey} {
        $self AddPending $room $sid $chat $evid $senderKey
        if {$room ne "" && [$self Has megolm_in/$room/$sid]} { $self Opened $room $sid }
    }

    method ScheduleTick {} {
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer }
        set TickTimer [tacky::clock after 60000 [mymethod Tick]]
    }

    method Tick {{now ""}} {
        set TickTimer ""
        if {$now eq ""} { set now [tacky::clock milliseconds] }
        # SAS timeouts; one ended SAS_KEEP_MS ago is forgotten, as is one
        # over and past its time (any peer may start one, so they must not
        # pile up).
        dict for {txn s} $Sas {
            if {[dict exists $s ended_at]} {
                if {$now - [dict get $s ended_at] >= $::tacky::xmpp::client::matrix::SAS_KEEP_MS} {
                    dict unset Sas $txn
                }
                continue
            }
            # One verification failing here (its cancel not written) stops
            # neither the others' timeouts nor the next tick.
            if {[catch {$self SasStep $txn [::tacky::xmpp::matrix::sas tick [dict get $s s] $now]} err]} {
                jlog warn "matrix: a verification's timeout: $err"
            }
            if {![dict exists $Sas $txn]} continue
            set st [dict get $Sas $txn s]
            if {[dict get $st stage] in {done cancelled} && $now >= [dict get $st deadline]} {
                dict unset Sas $txn
            }
        }
        $self AsideDue $now
        $self AskDue
        # A fallback key a week old is replaced in a long session too.
        if {$Live && $Acc ne "" && [$self A fb_at 0] > 0
                && $now - [$self A fb_at 0] >= $::tacky::xmpp::client::matrix::FALLBACK_ROTATE_MS} {
            $self PublishDevice
        }
        # The previous fallback key forgotten after a day.
        set at [$self A fb_prev_at 0]
        if {$Acc ne "" && $at > 0 && [$self A fallback_published 0] && $now - $at >= $::tacky::xmpp::client::matrix::FALLBACK_KEEP_MS} {
            catch {::tacky::olm account forget_fallback_key $Acc}
            set a [$self Get account]
            dict set a fb_prev_at 0
            $self SaveAccount account $a
        }
        if {$Live} { $self ScheduleTick }
    }

    # =====================================================================
    # The wire: iqs to the gateway
    # =====================================================================

    # An iq; CMD hears {ok STANZA} or {error {cond app text}}.
    method Iq {kind to payload cmd} {
        $client iq request -type $kind -to $to -payload $payload \
            -command [mymethod OnIqAnswer $cmd]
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
    # This device: registration, keys, the queue
    # =====================================================================

    # The device keys (cross-signed when the seeds are here), the one-time
    # keys topped up to OTK_TARGET, a fallback key when none is published.
    method DeviceKeys {} {
        set user [$self OwnMxid]
        set dev [$self OwnDevice]
        set dk [::tacky::xmpp::matrix::device_keys $Acc $user $dev]
        set xs [$self Get xsign]
        if {$xs ne ""} {
            set dk [::tacky::xmpp::matrix::sign_device_keys $xs $user $dk]
        }
        return $dk
    }

    # =====================================================================
    # Keys of users: <keys-query>, <keys-claim>
    # =====================================================================

    method QueryOwn {} {
        set me [$self OwnMxid]
        if {$me eq ""} return
        set OwnQueried 1
        $self Query [list $me] [mymethod OnOwnQueried]
    }

    # Our own node read (or not). A read that failed (a timeout, an error
    # other than item-not-found) is not "no cross-signing item": taken for
    # one, a device without our seeds would make new ones and replace the
    # account's keys for every contact (FR13 C2). It is asked again
    # OWN_RETRY_MS later, and nothing is made meanwhile.
    method OnOwnQueried {ok} {
        if {!$ok} {
            set OwnQueried 0
            jlog inform "matrix: our own keys were not read; asked again in\
                [expr {$::tacky::xmpp::client::matrix::OWN_RETRY_MS / 1000}] s"
            lappend Afters [tacky::clock after $::tacky::xmpp::client::matrix::OWN_RETRY_MS \
                [mymethod RetryOwn]]
            return
        }
        set OwnQueried 2
        $self MaybeBootstrap
    }

    method RetryOwn {} {
        if {$Live && !$OwnQueried} { $self QueryOwn }
    }

    # Ask the gateway for USERS' keys (pages of QUERY_PAGE); CMD hears 1|0.
    method Query {users cmd} {
        set users [lsort -unique $users]
        # Every user's keys are its PEP node's (megolm-0 §2.3): an XMPP
        # account's own, a Matrix user's as the gateway serves it at
        # u%srv@G (megolm-0 §10). One met at no JID has none to read.
        set known {}
        foreach u $users {
            if {[$self JidOf $u] ne ""} { lappend known $u }
        }
        if {![llength $known]} { {*}$cmd 0; return }
        set state [dict create left [llength $known] ok [expr {[llength $known] == [llength $users]}]]
        set token [incr ::tacky::xmpp::client::matrix::QuerySeq]
        set ::tacky::xmpp::client::matrix::QueryState($token) $state
        foreach u $known { $self QueryNative $u [mymethod OnNativeQueried $token $cmd] }
    }

    method OnNativeQueried {token cmd ok} {
        upvar #0 ::tacky::xmpp::client::matrix::QueryState($token) st
        if {![info exists st]} return
        if {!$ok} { dict set st ok 0 }
        dict incr st left -1
        if {[dict get $st left] <= 0} {
            set ok [dict get $st ok]
            unset st
            {*}$cmd $ok
        }
    }

    # One <user/> of a <keys-query> answer into user/ and device/ rows. A
    # device whose Ed25519 key changed under its id is blocked (<KeyChanged>);
    # one seen first on a verified user is <NewDevice>.
    # CHANGED 1: what the caller keeps beside the keys (a binding) did. The
    # rooms' hosts hear <Members> only of a read that changed something: the
    # nodes of all contacts are read at a sign-in.
    method TakeUserKeys {u {changed 0}} {
        set mxid [xsearch $u -get @id]
        if {![regexp {^@[^:]+:.+$} $mxid]} return
        set text [xsearch $u -get body]
        set obj [::tacky::xmpp::matrix::jparse $text]
        set now [tacky::clock milliseconds]
        set ops {}
        set user [$self Get user/$mxid]
        set dks [::tacky::xmpp::matrix::jget $obj device_keys]
        set fresh [expr {[xsearch $u -get @fresh] ne "0"}]
        # A non-answer: the gateway could not refresh the user (fresh='0'),
        # or names no device at all. What we hold stays as it is -- devices,
        # their trust, the master key -- and is asked again at the next send
        # (fetched_at untouched); only a user we hold nothing of takes it,
        # stale, to be asked again soon (B9, and B1's first step: an empty
        # answer was taken as "no master key", after which any master key
        # passed for the verified one).
        # (A PEP node read whole says what it says: an empty one is a user
        # with no devices, megolm-0 §2.3.)
        set native [expr {[xsearch $u -get @native] eq "1"}]
        if {!$fresh || (!$native && ![llength [::tacky::xmpp::matrix::jkeys $dks]])} {
            if {$user ne "" || [llength [$self Keys device/$mxid/*]]} {
                jlog inform "matrix: keys of $mxid not refreshed (fresh [expr {$fresh}]); the copy here kept"
                return
            }
        }
        set master [::tacky::xmpp::matrix::jget $obj master_key]
        set self_ [::tacky::xmpp::matrix::jget $obj self_signing_key]
        set mpub ""
        set spub ""
        if {$master ne "" && ![catch {::tacky::xmpp::matrix::check_csk $master $mxid master} p]} { set mpub $p }
        set oldMaster [dict getdef $user master ""]
        if {$mpub eq "" && $oldMaster ne "" && $mxid ne [$self OwnMxid]} {
            # A master key cannot be taken away in Matrix, only replaced:
            # one missing from an answer is not a change (the one held stays,
            # with its self-signing key), so it can neither clear the user's
            # verification nor let the next master key pass for this one.
            # Our own user is verified by our seeds alone, and a gateway that
            # lost our master key is given it again (MaybeBootstrap).
            set mpub $oldMaster
            set mj [dict getdef $user master_json ""]
            set master [expr {$mj eq "" ? "" : [::tacky::xmpp::matrix::jparse $mj]}]
            set sj [dict getdef $user self_json ""]
            if {$self_ eq "" && $sj ne ""} { set self_ [::tacky::xmpp::matrix::jparse $sj] }
        }
        if {$mpub ne "" && $self_ ne "" && ![catch {::tacky::xmpp::matrix::check_csk $self_ $mxid self_signing} p]
                && [::tacky::xmpp::matrix::verify_json $self_ $mxid ed25519:$mpub $mpub]} {
            set spub $p
        }
        set wasVerified [dict getdef $user verified 0]
        # Verified only while the master key is the one verified: kept when
        # unchanged, else re-derived from our own verification of it
        # (synced) or, for our own user, from our own seeds; any change of
        # the master key of a verified user clears it and is told.
        set verified [expr {$wasVerified && $oldMaster ne "" && $oldMaster eq $mpub}]
        set xv [$self Get xsign_verified/$mxid]
        if {$xv ne "" && [dict getdef $xv master ""] eq $mpub && $mpub ne ""} { set verified 1 }
        if {$mxid eq [$self OwnMxid] && $mpub ne "" && $mpub eq [dict getdef [$self XsignPublic] master ""]} {
            set verified 1
        }
        if {$wasVerified && !$verified} {
            jlog inform "matrix: the master key of $mxid changed; the user is no longer verified"
            $client emit matrix <KeyChanged> -mxid $mxid -device ""
        }
        dict set user verified $verified
        dict set user master $mpub
        dict set user master_json [expr {$master eq "" || $mpub eq "" ? "" : [::tacky::xmpp::matrix::jtext $master]}]
        dict set user self $spub
        dict set user self_json [expr {$spub eq "" ? "" : [::tacky::xmpp::matrix::jtext $self_]}]
        dict set user stream_id [xsearch $u -get @stream_id]
        dict set user fetched_at [expr {$fresh ? $now : 0}]
        dict set user fresh $fresh
        set was [$self Get user/$mxid]
        foreach f {verified master self} {
            if {[dict getdef $was $f -] ne [dict get $user $f]} { set changed 1 }
        }
        lappend ops [$self PutOp user/$mxid $user]
        set seen {}
        set trustTold {}
        # A user verified by a device of theirs alone (a SAS without the
        # master key, a bound OMEMO device): as the rows stand before this.
        set byDevice 0
        foreach {dev d} [$self DevicesOf $mxid] {
            if {[dict get $d trust] eq "verified" && [dict get $d verified_by] ne "master"
                    && !($mxid eq [$self OwnMxid] && $dev eq [$self OwnDevice])} { set byDevice 1 }
        }
        foreach dev [::tacky::xmpp::matrix::jkeys $dks] {
            set dk [::tacky::xmpp::matrix::jget $dks $dev]
            if {[catch {::tacky::xmpp::matrix::check_device_keys $dk $mxid $dev} keys]} {
                jlog inform "matrix: device $mxid $dev refused: $keys"
                continue
            }
            lappend seen $dev
            set old [$self Get device/$mxid/$dev]
            if {$old eq "" && [$self Has devgone/$mxid/$dev]} {
                # A device the gateway left out of an answer before: what we
                # knew of it comes back (its key checked as for any row).
                set old [$self Get devgone/$mxid/$dev]
                lappend ops [$self DelOp devgone/$mxid/$dev]
            }
            set ssk [expr {$spub ne "" && [::tacky::xmpp::matrix::verify_json $dk $mxid ed25519:$spub $spub]}]
            set d [dict create keys [::tacky::xmpp::matrix::jtext $dk] \
                curve25519 [dict get $keys curve25519] ed25519 [dict get $keys ed25519] \
                signed_by_ssk $ssk name [::tacky::xmpp::matrix::jval $dk unsigned device_display_name] \
                first_seen [dict getdef $old first_seen $now] last_used [dict getdef $old last_used 0] \
                trust [dict getdef $old trust unverified] verified_by [dict getdef $old verified_by ""]]
            if {$old ne "" && [dict get $old ed25519] ne [dict get $keys ed25519]} {
                dict set d trust blocked
                dict set d verified_by ""
                $client emit matrix <KeyChanged> -mxid $mxid -device $dev
            } elseif {$old eq "" && !$ssk && ([dict getdef $user verified 0] || $byDevice)
                    && !($mxid eq [$self OwnMxid] && $dev eq [$self OwnDevice])} {
                # Our own account's too: a device added to it reads nothing
                # until verified (PlanSession), and the user is asked.
                $client emit matrix <NewDevice> -mxid $mxid -device $dev
            }
            # A device that chains to a verified master key is verified.
            if {[dict get $d trust] ne "blocked" && $ssk && [dict getdef $user verified 0]} {
                dict set d trust verified
                dict set d verified_by master
            } elseif {[dict get $d verified_by] eq "master"} {
                dict set d trust unverified
                dict set d verified_by ""
            }
            if {$d ne [$self Get device/$mxid/$dev]} {
                set changed 1
                lappend ops [$self PutOp device/$mxid/$dev $d]
            }
            if {$old ne "" && [dict get $old trust] ne [dict get $d trust]} {
                lappend trustTold $dev [dict get $d trust]
            }
        }
        # Devices the gateway no longer lists are gone (their rows go), but
        # their key and trust are kept (devgone/): a device that comes back
        # is the one we knew, a blocked one stays blocked and another key
        # under its id is a changed key, whatever the gateway left out
        # between.
        foreach k [$self Keys device/$mxid/*] {
            set dev [lindex [split $k /] end]
            if {$dev ni $seen && !($mxid eq [$self OwnMxid] && $dev eq [$self OwnDevice])} {
                set gone [$self Get $k]
                set changed 1
                lappend ops [$self DelOp $k] [$self PutOp devgone/$mxid/$dev [dict create \
                    ed25519 [dict get $gone ed25519] curve25519 [dict get $gone curve25519] \
                    trust [dict get $gone trust] verified_by [dict getdef $gone verified_by ""] \
                    first_seen [dict getdef $gone first_seen 0] last_used [dict getdef $gone last_used 0]]]
                $self DevicesChangedFor $mxid
            }
        }
        $store commit $ops
        foreach {dev t} $trustTold { $client emit matrix <DeviceTrust> -mxid $mxid -device $dev -trust $t }
        if {$changed} { $self MembersTold $mxid }
    }

    # The hosts of the rooms MXID is in: what they show of it changed.
    method MembersTold {mxid} {
        foreach room [$self RoomsOf $mxid] {
            set jid [dict getdef [$self Get room/$room] jid ""]
            if {$jid ne ""} { $client emit matrix <Members> -jid $jid }
        }
    }

    # The devices of MXID as {dev dict ...}.
    method DevicesOf {mxid} {
        set out {}
        foreach k [$self Keys device/$mxid/*] {
            lappend out [lindex [split $k /] end] [$self Get $k]
        }
        return $out
    }

    # The rooms MXID is a member of, by our room/ rows.
    method RoomsOf {mxid} {
        set out {}
        foreach k [$self Keys room/*] {
            set r [$self Get $k]
            if {[dict exists [dict getdef $r members {}] $mxid]} { lappend out [string range $k 5 end] }
        }
        return $out
    }

    # A member's devices changed: the outbound sessions of the rooms we
    # share with them rotate at the next send.
    method DevicesChangedFor {mxid} {
        foreach room [$self RoomsOf $mxid] {
            set o [$self Get megolm_out/$room]
            if {$o ne ""} {
                dict set o members_changed 1
                $self Put megolm_out/$room $o
            }
        }
    }

    # Claim one-time keys for DEVS ({mxid dev ...}); CMD hears the list of
    # {mxid dev key} claimed (a KeyObject's key, its signature checked).
    method Claim {devs cmd} {
        if {![llength $devs]} { {*}$cmd {}; return }
        $self ClaimNative $devs $cmd
    }

    # =====================================================================
    # Olm sessions
    # =====================================================================

    # The newest Olm session with the device of curve key CURVE: {key handle}
    # or {} (the caller frees the handle).
    method OlmSession {curve} {
        set best ""
        set bestAt -1
        foreach k [$self Keys olm/$curve/*] {
            set at [dict getdef [$self Get $k] last_used 0]
            if {$at > $bestAt} { set best $k; set bestAt $at }
        }
        if {$best eq ""} { return {} }
        if {[catch {::tacky::olm session from_bytes [binary decode base64 [dict get [$self Get $best] pickle]]} h]} {
            return {}
        }
        list $best $h
    }

    method SessionOp {key h mxid dev} {
        set rec [$self Get $key]
        dict set rec pickle [binary encode base64 [::tacky::olm session to_bytes $h]]
        dict set rec mxid $mxid
        dict set rec device $dev
        dict set rec last_used [tacky::clock milliseconds]
        $self PutOp $key $rec
    }

    # Olm-encrypt TYPE CONTENT for the device (mxid, dev) we hold a session
    # with: {key ciphertext-object-entry} or "" when there is none.
    # OPSVAR given: the ratchet's op is left there for the caller, who stores
    # it before the message goes.
    method OlmEncryptFor {mxid dev etype content {opsVar ""}} {
        set d [$self Get device/$mxid/$dev]
        if {$d eq ""} { return "" }
        set curve [dict get $d curve25519]
        set s [$self OlmSession $curve]
        if {![llength $s]} { return "" }
        lassign $s key h
        set id [::tacky::olm account identity $Acc]
        set plain [::tacky::xmpp::matrix::olm_wrap [$self OwnMxid] [dict get $id ed25519] \
            $mxid [dict get $d ed25519] $etype $content]
        set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
        set op [$self SessionOp $key $h $mxid $dev]
        ::tacky::olm session free $h
        if {$opsVar ne ""} {
            upvar 1 $opsVar ops
            lappend ops $op
        } else {
            $store commit [list $op]
        }
        ::tacky::xmpp::matrix::olm_event [dict get $id curve25519] $curve \
            [dict get $enc type] [dict get $enc body]
    }

    # Sessions with every device of DEVS ({mxid dev ...}) we have none with,
    # from claimed keys; CMD hears the devices still without one.
    method EnsureOlm {devs cmd} {
        set need {}
        foreach {m d} $devs {
            set dev [$self Get device/$m/$d]
            if {$dev eq ""} continue
            if {![llength [$self Keys olm/[dict get $dev curve25519]/*]]} { lappend need $m $d }
        }
        if {![llength $need]} { {*}$cmd {}; return }
        $self Claim $need [mymethod OnEnsureClaimed $need $cmd]
    }

    method OnEnsureClaimed {need cmd claimed {got {}}} {
        set ops {}
        set curves {}
        foreach c [lrange $claimed 0 $::tacky::xmpp::client::matrix::OLM_SLICE-1] {
            lassign $c m d key
            set dev [$self Get device/$m/$d]
            if {$dev eq "" || [catch {::tacky::olm session outbound $Acc [dict get $dev curve25519] $key} h]} {
                if {$dev eq ""} { set h "the device is gone" }
                jlog inform "matrix: no Olm session with $m $d: $h"
                continue
            }
            set sid [::tacky::olm session id $h]
            lappend ops [$self SessionOp olm/[dict get $dev curve25519]/$sid $h $m $d]
            ::tacky::olm session free $h
            lappend curves [dict get $dev curve25519]
            dict set got $m/$d 1
        }
        if {[llength $ops]} { $store commit $ops }
        foreach curve $curves { $self PruneOlm $curve }
        set claimed [lrange $claimed $::tacky::xmpp::client::matrix::OLM_SLICE end]
        if {[llength $claimed]} {
            $self Later OnEnsureClaimed $need $cmd $claimed $got
            return
        }
        set missing {}
        foreach {m d} $need {
            if {![dict exists $got $m/$d]} { lappend missing $m $d }
        }
        {*}$cmd $missing
    }

    # =====================================================================
    # To-device out
    # =====================================================================

    # <to-device/> iqs: MSGS a list of {mxid dev content-typed}, in as many
    # iqs as keep each one's JSON under TODEVICE_MAX bytes (the gateway
    # refuses one over 64 KiB with <too-large/>). CMD, when given, hears the
    # {mxid dev ...} of every iq the gateway did not take, once all answered
    # (AUDIT-B B6: one iq for every recipient of a room key, its refusal
    # ignored, every recipient marked as having the key).
    method ToDevice {etype msgs {cmd ""}} {
        set failed {}
        if {[llength $msgs]} { set failed [$self ToDeviceNative $etype $msgs] }
        if {$cmd ne ""} { {*}$cmd $failed }
    }

    # TYPE CONTENT to every device in DEVS ({mxid dev ...}) Olm-encrypted;
    # sessions made first. CMD hears the devices with no Olm session to
    # reach them by, and those whose <to-device/> the gateway refused.
    method SendOlm {devs etype content cmd} {
        $self EnsureOlm $devs [mymethod OnSendOlmReady $devs $etype [$self Hold $content] $cmd]
    }

    # TOK holds the content (Hold). More devices than OLM_SLICE are gone
    # through in slices, the event loop free between them (a room of five
    # hundred with two devices each stopped it for over a second): UNREACHED
    # and FAILED are those of the slices before. A slice's ratchets are
    # stored in one commit, before its messages go. The stream lost on the
    # way (another PoolGen), those left count as failed.
    method OnSendOlmReady {devs etype tok cmd missing} {
        set skip [dict create]
        foreach {m d} $missing { dict set skip $m/$d 1 }
        set left {}
        foreach {m d} $devs { if {![dict exists $skip $m/$d]} { lappend left $m $d } }
        $self OlmSlice $left $etype $tok $cmd $PoolGen $missing {}
    }
    method OlmSlice {devs etype tok cmd gen unreached failed} {
        if {$gen != $PoolGen} {
            lappend failed {*}$devs
            set devs {}
        }
        set n [expr {2 * $::tacky::xmpp::client::matrix::OLM_SLICE}]
        set content [dict getdef $Held $tok ""]
        set msgs {}
        set ops {}
        foreach {m d} [lrange $devs 0 $n-1] {
            set ev [$self OlmEncryptFor $m $d $etype $content ops]
            if {$ev eq ""} {
                lappend unreached $m $d
                continue
            }
            lappend msgs [list $m $d $ev]
        }
        # (An answer to an Olm message still being taken goes on the session it
        # came on: what that moved is stored with it, not after it.)
        if {[llength $ops]} { $store commit [list {*}$Along {*}$ops]; set Along {} }
        if {[llength $msgs]} { lappend failed {*}[$self ToDeviceNative m.room.encrypted $msgs] }
        set devs [lrange $devs $n end]
        if {[llength $devs]} {
            $self Later OlmSlice $devs $etype $tok $cmd $gen $unreached $failed
            return
        }
        $self Take $tok
        if {$cmd ne ""} { {*}$cmd $unreached $failed }
    }

    # =====================================================================
    # The gateway's iqs (§2.6): taken, answered, then worked through
    # =====================================================================

    proc Fail {cond {app ""}} {
        if {$app ne ""} {
            ::tacky::xmpp::fail $cond -app [j $app -ns $::tacky::xmpp::client::matrix::NS]
        }
        ::tacky::xmpp::fail $cond
    }

    # The taken items, oldest first. An item whose work waits for an answer
    # (an Olm message from a device whose keys are asked first) stays in the
    # inbox until that answer (rule 5 kept for that path too), and with it
    # the later ones of its sender, whose order counts; nobody else's wait.
    method Work {} {
        if {$Working} return
        set Working 1
        try {
            foreach k [$self Keys inbox/*] {
                set item [$self Get $k]
                if {[dict exists $Aside [$self ItemSender $item]]} continue
                set r ""
                if {[catch {$self Item [dict get $item tag] [::tacky::core::xml::parse [dict get $item xml]] $k} r]} {
                    jlog warn "matrix: a gateway item was dropped: $r"
                    set r ""
                }
                if {$r eq "wait"} {
                    # (A read that failed at once has set it aside already.)
                    set sender [$self ItemSender $item]
                    if {![dict exists $Aside $sender]} { dict set Aside $sender asked }
                    continue
                }
                if {[$self Has $k]} { $self Del $k }
            }
            $self AsideTrim
        } finally {
            set Working 0
        }
    }
    # Senders whose items wait -> `asked` while their keys are being read, or
    # {TRIES DUE}: the read failed, and is tried again when their keys come
    # another way (OnNativeItems), at DUE (Tick), and at the next session.
    variable Aside {}

    # The user an inbox item is from (its row says it; one an older version
    # filed has it in its XML alone).
    method ItemSender {item} {
        if {[dict exists $item sender]} { return [dict get $item sender] }
        if {[catch {xsearch [::tacky::core::xml::parse [dict get $item xml]] -get @sender} sender]} { return "" }
        return $sender
    }

    # The waiting item KEY of SENDER is done (or dropped): out of the inbox,
    # and the sender's others worked through.
    method ItemDone {key sender} {
        if {$key eq ""} return
        if {[$self Has $key]} { $self Del $key }
        $self AsideOver $sender
    }

    # SENDER's keys were not read: its items wait, the next try a minute
    # from now, then twice as long each time, an hour at most.
    method SetAside {sender} {
        lassign [dict getdef $AsideTries $sender 0] n
        dict set AsideTries $sender [incr n]
        dict set Aside $sender [list $n [expr {[tacky::clock milliseconds] + min(60000 << min($n - 1, 6), 3600000)}]]
    }
    variable AsideTries {}
    method AsideOver {sender} {
        if {![dict exists $Aside $sender]} return
        dict unset Aside $sender
        $self Later Work
    }
    # The senders due for another try at NOW.
    method AsideDue {now} {
        dict for {sender st} $Aside {
            if {$st ne "asked" && $now >= [lindex $st 1]} { $self AsideOver $sender }
        }
    }

    # What waits for keys that could not be read is bounded: ASIDE_KEEP_MS
    # old at most, ASIDE_USER items a sender (our own account's devices have
    # no such bound) and ASIDE_MAX in all, the oldest let go first, and those
    # of people we share nothing with before any other's. What waits for a
    # read under way is let be: its answer is a moment off.
    method AsideTrim {} {
        if {![dict size $Aside]} {
            set AsideTries [dict create]
            return
        }
        set now [tacky::clock milliseconds]
        set by [dict create]
        set drop {}
        set me [$self OwnMxid]
        foreach k [lreverse [$self Keys inbox/*]] {
            set item [$self Get $k]
            set sender [$self ItemSender $item]
            if {[dict getdef $Aside $sender asked] eq "asked"} continue
            set at [dict getdef $item at ""]
            if {($at ne "" && $now - $at >= $::tacky::xmpp::client::matrix::ASIDE_KEEP_MS)
                    || ($sender ne $me
                        && [llength [dict getdef $by $sender {}]] >= $::tacky::xmpp::client::matrix::ASIDE_USER)} {
                lappend drop $k
            } else {
                dict lappend by $sender $k
            }
        }
        set strangers {}
        set known {}
        set n 0
        dict for {sender ks} $by { incr n [llength $ks] }
        if {$n > $::tacky::xmpp::client::matrix::ASIDE_MAX} {
            dict for {sender ks} $by {
                if {[$self Fellow $sender]} { lappend known {*}$ks } else { lappend strangers {*}$ks }
            }
            lappend drop {*}[lrange [concat [lsort $strangers] [lsort $known]] 0 \
                [expr {$n - $::tacky::xmpp::client::matrix::ASIDE_MAX - 1}]]
        }
        if {![llength $drop]} return
        jlog warn "matrix: [llength $drop] to-device message(s) let go: their senders' keys could not be read"
        $store commit [lmap k $drop { $self DelOp $k }]
    }

    # Whether MXID is ourselves, a contact, or in a room with us.
    method Fellow {mxid} {
        expr {$mxid eq [$self OwnMxid] || [llength [$self RoomsOf $mxid]] || [$self InRoster $mxid]}
    }

    # One item; "wait" when it is not done yet (ItemDone ends it).
    method Item {tag node {key ""}} {
        if {$tag ne "to-device"} { return "" }
        set etype [xsearch $node -get @type]
        set sender [xsearch $node -get @sender]
        set content [::tacky::xmpp::matrix::jparse [xsearch $node -get body]]
        return [$self OnToDevice $etype $sender $content $key]
    }

    # One to-device event for this device.
    method OnToDevice {etype sender content {key ""}} {
        switch -glob -- $etype {
            m.room.encrypted { return [$self OnOlm $sender $content $key] }
            m.key.verification.* { $self SasToDevice $etype $sender $content }
            m.room_key_request { $self OnKeyRequest $sender "" $content }
            m.room_key.withheld - org.matrix.room_key.withheld { $self OnWithheld $sender $content }
            m.dummy {}
            default { jlog debug "matrix: a to-device $etype from $sender ignored" }
        }
    }

    # The device of MXID whose Curve25519 key is CURVE: {dev record} or {}.
    method DeviceByCurve {mxid curve} {
        if {[regexp {[][*?\\]} $mxid]} {
            # Not a prefix (Keys globs it): as DevicesOf has it.
            foreach {dev d} [$self DevicesOf $mxid] {
                if {[dict get $d curve25519] eq $curve} { return [list $dev $d] }
            }
            return {}
        }
        # The first of MXID's devices in key order, as DevicesOf lists them.
        set pre device/$mxid/
        set best ""
        foreach k [dict keys [dict getdef $Curve $curve {}]] {
            if {[string equal -length [string length $pre] $pre $k]
                    && ($best eq "" || [string compare $k $best] < 0)} {
                set best $k
            }
        }
        if {$best eq ""} { return {} }
        list [lindex [split $best /] end] [$self Get $best]
    }

    # The users (user/ rows) DeviceByCurve may find a device of CURVE for,
    # sorted: those one of whose devices has that key, and any whose
    # mxid DevicesOf would glob.
    method UsersByCurve {curve} {
        set out {}
        foreach k [dict keys [dict getdef $Curve $curve {}]] {
            set rest [string range $k 7 end]
            set p -1
            while {[set p [string first / $rest $p+1]] >= 0} {
                set u [string range $rest 0 $p-1]
                if {[dict exists $St user/$u]} { dict set out $u 1 }
            }
        }
        foreach uk [lsearch -all -inline -regexp [dict keys [dict getdef $Ns user {}]] {[][*?\\]}] {
            dict set out [string range $uk 5 end] 1
        }
        lmap uk [lsort [lmap u [dict keys $out] { string cat user/ $u }]] { string range $uk 5 end }
    }

    # An Olm message: the session found (or made from a pre-key message),
    # the five checks, then the plaintext's type.
    method OnOlm {sender content {key ""}} {
        set id [::tacky::olm account identity $Acc]
        set ours [dict get $id curve25519]
        set b [::tacky::xmpp::matrix::olm_body $content $ours]
        set sk [dict get $b sender_key]
        set found [$self DeviceByCurve $sender $sk]
        if {![llength $found]} {
            # A device we have not seen: its keys first, then the message.
            $self Query [list $sender] [mymethod OnOlmQueried $sender $content $key]
            return [expr {$key ne "" ? "wait" : ""}]
        }
        $self OpenOlm $sender $content $b $found $key
        return
    }

    method OnOlmQueried {sender content key ok} {
        # Done already (a second answer after a reconnect took it again).
        if {$key ne "" && ![$self Has $key]} return
        if {!$ok && $key ne ""} {
            # The keys could not be asked: the item stays for the next try.
            jlog inform "matrix: an Olm message from $sender waits: its sender's keys were not answered"
            $self SetAside $sender
            $self AsideTrim
            return
        }
        if {[catch {$self OlmQueried $sender $content $key} err]} {
            jlog inform "matrix: an Olm message from $sender dropped: $err"
        }
        $self ItemDone $key $sender
    }

    method OlmQueried {sender content key} {
        set id [::tacky::olm account identity $Acc]
        set b [::tacky::xmpp::matrix::olm_body $content [dict get $id curve25519]]
        set found [$self DeviceByCurve $sender [dict get $b sender_key]]
        if {![llength $found]} {
            jlog inform "matrix: an Olm message from an unknown device of $sender dropped"
            return
        }
        $self OpenOlm $sender $content $b $found $key
    }

    # KEY is its inbox/ row, "" for none.
    method OpenOlm {sender content b found {key ""}} {
        lassign $found dev d
        set sk [dict get $b sender_key]
        set id [::tacky::olm account identity $Acc]
        set plain ""
        set spent ""
        set ops {}
        # Every session we hold with that key, newest first.
        set keys [lsort -command [mymethod ByUse] [$self Keys olm/$sk/*]]
        foreach k $keys {
            if {[catch {::tacky::olm session from_bytes [binary decode base64 [dict get [$self Get $k] pickle]]} h]} continue
            if {![catch {::tacky::olm session decrypt $h [dict get $b type] [dict get $b body]} p]} {
                set plain $p
                lappend ops [$self SessionOp $k $h $sender $dev]
                ::tacky::olm session free $h
                break
            }
            ::tacky::olm session free $h
        }
        if {$plain eq "" && [dict get $b type] == 0} {
            if {![catch {::tacky::olm session inbound $Acc $sk [dict get $b body]} r]} {
                set h [dict get $r session]
                set sid [::tacky::olm session id $h]
                if {[$self Has olm/$sk/$sid]} {
                    # A pre-key message taken before, again (under the
                    # fallback key, which stays): a replay, and the session
                    # it would make is the one we hold, from its start.
                    ::tacky::olm session free $h
                    jlog inform "matrix: a pre-key message from $sender $dev replayed; dropped"
                    return
                }
                set plain [dict get $r plaintext]
                # The one-time key consumed: the account and the session in
                # one transaction (the OMEMO rule).
                lappend ops [$self AccountOp] [$self SessionOp olm/$sk/$sid $h $sender $dev]
                ::tacky::olm session free $h
                # Its pool item, if it is still there, goes (megolm-0 §4.1).
                set spent [::tacky::xmpp::matrix::prekey_one_time_key [dict get $b body]]
                lappend ops {*}[$self PoolUsedOps $spent] {*}[$self LiveUsedOps $spent]
            }
        }
        if {$plain eq ""} {
            # Nothing opens it (a duplicate, a replayed pre-key message,
            # garbage): a new session announced with m.dummy (the spec's
            # unwedging), at most once an hour a device; the sessions we
            # hold stay, as one message anyone can forge must not cost the
            # ones the peer still sends on (AUDIT-B B11).
            if {[llength $ops]} { $store commit $ops }
            jlog inform "matrix: an Olm message from $sender $dev does not decrypt"
            $self Unwedge $sender $dev $sk
            return
        }
        # The ratchet, and what the message brought, in one commit (rule 5): a
        # device that dies between two would have moved past a room key it
        # does not have, its message in the inbox opening no more. That row
        # goes with it: found again, it would read as a broken session.
        if {$key ne "" && [$self Has $key]} { lappend ops [$self DelOp $key] }
        set Along $ops
        try {
            $self OlmSays $sender $dev $d $plain $id
        } finally {
            if {[llength $Along]} {
                set ops $Along
                set Along {}
                $store commit $ops
            }
            $self PoolUsed $spent
            $self PruneOlm $sk
        }
    }

    # What the Olm message PLAIN of SENDER's device DEV (row D) says to us
    # (ID our identity): the five checks, then its type's work.
    method OlmSays {sender dev d plain id} {
        set p [::tacky::xmpp::matrix::olm_check [encoding convertfrom utf-8 $plain] $sender \
            [dict get $d ed25519] [$self OwnMxid] [dict get $id ed25519]]
        set etype [::tacky::xmpp::matrix::jval $p type]
        set c [::tacky::xmpp::matrix::jget $p content]
        switch -glob -- $etype {
            m.room_key { $self OnRoomKey $sender $dev $d $c 0 }
            m.forwarded_room_key { $self OnForwardedKey $sender $dev $d $c }
            m.room_key_request { $self OnKeyRequest $sender $dev $c }
            m.room_key.withheld { $self OnWithheld $sender $c }
            m.key.verification.* { $self SasToDevice $etype $sender $c }
            io.element.call.encryption_keys - m.rtc.encryption_key {
                # A MatrixRTC call's media key (matrixrtc.tcl): only ever
                # taken here, out of Olm; one sent in the clear reaches
                # OnToDevice's default and is dropped.
                # A MUX voice channel's (megolm-0 §9, muxvoice.tcl) is known
                # by the room id it names, which muxvoice checks against
                # its call's channel; any other is a gateway room's.
                set mine 0
                if {[$client has muxvoice]} {
                    catch {set mine [$client muxvoice OnCallKey \
                        [::tacky::xmpp::matrix::jval $c room_id] $sender $dev $c]}
                }
                if {$mine ne "1" && [$client has matrixrtc]} { $client matrixrtc OnKey $sender $dev $c }
            }
            m.dummy {}
            default { jlog debug "matrix: an Olm $etype from $sender ignored" }
        }
    }

    # A new Olm session with (MXID, DEV) of curve key CURVE, from a claimed
    # key, announced with m.dummy; once an hour a device at most.
    method Unwedge {mxid dev curve} {
        set now [tacky::clock milliseconds]
        if {$now - [dict getdef $Unwedged $curve 0] < $::tacky::xmpp::client::matrix::UNWEDGE_MS} return
        dict set Unwedged $curve $now
        set devs [list $mxid $dev]
        $self Claim $devs [mymethod OnEnsureClaimed $devs \
            [mymethod OnSendOlmReady $devs m.dummy [$self Hold [::tacky::xmpp::matrix::jobj]] ""]]
    }
    # curve key -> when Unwedge last made a session with it
    variable Unwedged {}

    # The Olm sessions with the device of CURVE beyond the OLM_MAX most
    # recently used go (AUDIT-B B19: every pre-key message that opened none
    # made one more, and each message tried them all).
    method PruneOlm {curve} {
        set keys [lsort -command [mymethod ByUse] [$self Keys olm/$curve/*]]
        set extra [lrange $keys $::tacky::xmpp::client::matrix::OLM_MAX end]
        if {![llength $extra]} return
        $store commit [lmap k $extra { $self DelOp $k }]
    }

    method ByUse {a b} {
        expr {[dict getdef [$self Get $b] last_used 0] - [dict getdef [$self Get $a] last_used 0]}
    }

    # An m.room_key: the inbound session stored, bound to the device whose
    # Olm session brought it (rule 3), then its placeholders opened.
    # BACKUP 1 (matrixbackup's ImportOne, since 1.3.0): a session restored
    # from the key backup, whose session_data anyone holding the backup's
    # public key (the gateway among them) can have written. It is bound to
    # no device (its claimed keys are kept, never looked up), its rows read
    # sender_fp `backup` (FpOf) and untrusted_sender, and it never replaces
    # or downgrades a record that came over Olm or from a verified device's
    # forward; another backup copy replaces it only at a lower first index
    # (the handle's own, not the gateway's claim). Any key that came over
    # Olm or from a verified device replaces it (the Fable review of r13,
    # H1 and M6).
    method OnRoomKey {sender dev d c forwarded {backup 0}} {
        if {[::tacky::xmpp::matrix::jval $c algorithm] ne $::tacky::xmpp::client::matrix::MEGOLM} return
        set room [::tacky::xmpp::matrix::jval $c room_id]
        set sid [::tacky::xmpp::matrix::jval $c session_id]
        set key [::tacky::xmpp::matrix::jval $c session_key]
        if {$room eq "" || $sid eq "" || $key eq ""} return
        set cmd [expr {$forwarded ? "import" : "new"}]
        if {[catch {::tacky::olm inbound $cmd $key} h]} {
            jlog inform "matrix: a room key from $sender does not open: $h"
            return
        }
        if {[::tacky::olm inbound id $h] ne $sid} {
            ::tacky::olm inbound free $h
            jlog inform "matrix: a room key from $sender names another session"
            return
        }
        set senderKey [dict get $d curve25519]
        set senderEd [dict get $d ed25519]
        set senderMxid $sender
        set senderDev $dev
        if {$forwarded} {
            set senderKey [::tacky::xmpp::matrix::jval $c sender_key]
            set senderEd [::tacky::xmpp::matrix::jval $c sender_claimed_ed25519_key]
            set senderMxid ""
            set senderDev ""
            # The device the key claims, when we know it by both its keys,
            # names the sender; never for a backup's copy, which vouches for
            # nothing.
            # (The users one of whose devices has the key, in user/ row
            # order: the others find none.)
            foreach u [expr {$backup ? {} : [$self UsersByCurve $senderKey]}] {
                set f [$self DeviceByCurve $u $senderKey]
                if {[llength $f] && [dict get [lindex $f 1] ed25519] eq $senderEd} {
                    set senderMxid $u; set senderDev [lindex $f 0]; break
                }
            }
        }
        set first [::tacky::olm inbound first_index $h]
        set new [dict create pickle [binary encode base64 [::tacky::olm inbound to_bytes $h]] \
            sender_key $senderKey ed25519 $senderEd mxid $senderMxid device $senderDev \
            forwarded $forwarded first_index $first backup [expr {$backup ? 1 : 0}]]
        ::tacky::olm inbound free $h
        set k megolm_in/$room/$sid
        set old [$self Get $k]
        if {$backup && ![$self BackupMayFile $old $senderKey $first]} {
            jlog inform "matrix: a backed-up session of $room held already from its sender or at a lower index; kept"
            return
        }
        # A vouched key over a backup's copy of the same binding: the rows
        # opened under the copy are re-marked once it is filed (Remark), as
        # are those of a forward that named a device nobody has.
        set vouched ""
        if {$old eq ""} {
            $self Put $k [dict merge $new [dict create seen {} alts {}]]
        } elseif {[dict get $old sender_key] eq $senderKey} {
            # The same binding again.
            set use [$self KeyOver $old $new]
            if {$use eq ""} return
            $self Put $k [dict merge $use [dict create seen [dict getdef $old seen {}] \
                alts [dict getdef $old alts {}]]]
            set vouched [Outvouched $old $use]
        } else {
            # The same session id from another device: every member that got
            # the sender's room key holds a valid copy of it, so the first
            # binding is never re-bound (Mallory re-sending Alice's key would
            # make every later event of Alice's "another sender than its
            # key's"). The other is kept beside it, keyed by its Curve25519
            # key, and an event picks the binding its own sender_key names
            # (Binding), the sender then checked against the gateway's
            # (AUDIT-B B4).
            set alts [dict getdef $old alts {}]
            set a [dict getdef $alts $senderKey ""]
            if {$a ne ""} {
                # (An alt carries its own backup mark.)
                set use [$self KeyOver $a $new]
                if {$use eq ""} return
            } elseif {[dict size $alts] >= $::tacky::xmpp::client::matrix::ALTS_MAX} {
                jlog inform "matrix: a room key from $sender for a session held already dropped (bindings full)"
                return
            } else {
                set use $new
            }
            jlog inform "matrix: a room key from $sender names a session another device brought; kept beside it"
            if {$a ne ""} { set vouched [Outvouched $a $use] }
            dict set alts $senderKey $use
            dict set old alts $alts
            $self Put $k $old
        }
        $Backup Noted $room $sid
        $self NoteUnowned $new
        set p [$self Get pending/$room/$sid]
        $self Opened $room $sid
        # Our request is withdrawn once no line waits for the session: not
        # while some are from before its first index. A backup's copy leaves
        # it open: our verified devices' answer, a key they can vouch for,
        # replaces the copy (review13 R13-E2E-3).
        if {!$backup && ![$self Has pending/$room/$sid]} { $self Cancel $p }
        if {$vouched ne ""} { $self Remark $room $k $senderKey $vouched }
    }

    # The sender_fp that rows opened under OLD bear and shed now that USE is
    # the binding's record, "" where they keep it.
    proc Outvouched {old use} {
        if {[dict getdef $use backup 0] || [dict getdef $use mxid ""] eq ""} { return "" }
        if {[dict getdef $old backup 0]} { return backup }
        if {[dict getdef $old forwarded 0] && [dict getdef $old mxid ""] eq ""
                && [dict get $old ed25519] ne [dict get $use ed25519]} { return [dict get $old ed25519] }
        return ""
    }

    # The record that stands when the key NEW comes for the binding whose
    # record is OLD, "" when OLD stays as it is. A backup's copy gives way to
    # any other key, and replaces none but another copy (BackupMayFile). A
    # key from its sender gives way to its own at an earlier index alone.
    # With a forward among the two, the earlier one is taken only when it is
    # provably the same session (SameRatchet), and it brings its ratchet
    # alone: whose the session is stays said by the sender's own key. Of two
    # forwards that name different Ed25519 keys for it, the one whose device
    # we know by both its keys stands, the first where that tells nothing.
    method KeyOver {old new} {
        if {[dict get $new backup] || [dict getdef $old backup 0]} { return $new }
        set oldFwd [dict getdef $old forwarded 0]
        set newFwd [dict get $new forwarded]
        set oldAt [dict getdef $old first_index 0]
        set newAt [dict get $new first_index]
        set sameEd [expr {[dict get $old ed25519] eq [dict get $new ed25519]}]
        if {!$oldFwd && !$newFwd} {
            if {$oldAt <= $newAt && $sameEd} { return "" }
            return $new
        }
        if {$newFwd} {
            if {$oldFwd && !$sameEd && [dict getdef $old mxid ""] eq "" && [dict get $new mxid] ne ""} {
                # (Its start stays the earlier of the two.)
                if {$oldAt < $newAt && [SameRatchet $old $new]} {
                    return [dict replace $new pickle [dict get $old pickle] first_index $oldAt]
                }
                return $new
            }
            if {$newAt >= $oldAt || !$sameEd || ![SameRatchet $new $old]} { return "" }
            return [dict replace $old pickle [dict get $new pickle] first_index $newAt]
        }
        # The sender's own over a forward: the forward's earlier start kept
        # when it leads to the sender's.
        if {$oldAt < $newAt && $sameEd && [SameRatchet $old $new]} {
            return [dict replace $new pickle [dict get $old pickle] first_index $oldAt]
        }
        return $new
    }

    # Whether the session record EARLY, advanced to the first index of LATE,
    # is LATE: the ratchet runs one way, so only the session itself, from
    # further back, does.
    proc SameRatchet {early late} {
        set hs {}
        try {
            foreach rec [list $early $late] {
                lappend hs [::tacky::olm inbound from_bytes [binary decode base64 [dict get $rec pickle]]]
            }
            lassign $hs e l
            set at [::tacky::olm inbound first_index $l]
            return [expr {[::tacky::olm inbound id $e] eq [::tacky::olm inbound id $l]
                && [::tacky::olm inbound first_index $e] <= $at
                && [::tacky::olm inbound export $e $at] eq [::tacky::olm inbound export $l $at]}]
        } on error {} {
            return 0
        } finally {
            foreach h $hs { ::tacky::olm inbound free $h }
        }
    }

    # The rows opened under a backup's copy of the binding SENDERKEY of the
    # session at K (or under a forward whose device nobody has), now that a
    # vouched key replaced it: their sender_fp WAS (`backup`, or the key the
    # forward named) becomes the sending device's (FpOf), for each event the
    # record saw whose row's author is the key's (Refusal's rule, which a
    # backup's copy, naming nobody, could not apply). Left as they are while
    # another binding of the session is still a backup's copy: the seen
    # events are the session's, not a binding's.
    method Remark {room k senderKey was} {
        set rec [$self Get $k]
        if {$rec eq "" || [dict getdef $rec backup 0]} return
        dict for {- a} [dict getdef $rec alts {}] {
            if {[dict getdef $a backup 0]} return
        }
        set bind [$self Binding $rec $senderKey]
        set fp [$self FpOf $bind]
        set sm [dict get $bind mxid]
        set chats {}
        dict for {j r} $JidRoom {
            if {$r eq $room} { lappend chats $j $j?join }
        }
        set n 0
        dict for {- evid} [dict getdef $rec seen {}] {
            foreach chat $chats {
                set row [$client message messagestore rowByTarget $chat $evid]
                if {$row eq "" || [dict get $row sender_fp] ne $was} continue
                if {$sm ne "" && [$self RowAuthor $chat $row] ne $sm} continue
                set ts [$client message messagestore matrixRemarked $chat [dict get $row timestamp] $fp $was]
                if {$ts ne ""} {
                    incr n
                    $client message EmitMessagePatch $chat $ts
                }
            }
        }
        if {$n} { jlog inform "matrix: $n rows of $room opened from the key backup re-marked by their sender's key" }
    }

    # Whether a backup's copy of a session (sender key SENDERKEY, first index
    # FIRST, the handle's) may be filed beside or over the record OLD: only
    # where OLD holds no binding of that key, or holds a backup's copy of it
    # at a higher first index.
    method BackupMayFile {old senderKey first} {
        if {$old eq ""} { return 1 }
        if {[dict get $old sender_key] eq $senderKey} {
            set a $old
        } else {
            set a [dict getdef [dict getdef $old alts {}] $senderKey ""]
            if {$a eq ""} { return 1 }
            # An alt carries its own backup mark (Binding merges it over
            # the record's).
            if {![dict exists $a backup]} { dict set a backup 0 }
        }
        expr {[dict getdef $a backup 0] && $first < [dict getdef $a first_index 0]}
    }

    # The sender_fp of a row opened with the session record REC: the
    # sending device's Ed25519 key, or `backup` for a session restored
    # from the key backup (OnRoomKey), which names no device.
    method FpOf {rec} {
        if {[dict getdef $rec backup 0]} { return backup }
        dict get $rec ed25519
    }

    # FpOf for the line STANZA (facts F) of CHAT. The owner of the session's
    # key is proven, and is whom the line names. Whose nick it stands under
    # is the message's word alone where the room never showed us that
    # occupant (NativeAuthor's last resort: Openfire's archive keeps what the
    # sender wrote there), so a member could send another's genuine event
    # again under his own nick. Where one event is a line of two nicks, both
    # get `claimed:` before the key, but one the room showed.
    method RowFp {rec stanza chat f} {
        set fp [$self FpOf $rec]
        if {$fp eq "backup" || ![dict getdef $f native 0]
                || [xsearch $stanza -get @type] ne "groupchat" || [$self ShownJid $stanza $chat] ne ""} {
            return $fp
        }
        set nick [jid resource [xsearch $stanza -get @from]]
        set others [lmap row [$client message messagestore rowsByTarget $chat [dict get $f id]] {
            if {[RowNick $row] eq $nick} continue
            set row
        }]
        if {![llength $others]} { return $fp }
        jlog inform "matrix: one event of $chat stands under $nick and under another nick"
        foreach row $others {
            if {[dict get $row sender_fp] ne $fp || [$self ShownAs $chat [RowNick $row] \
                    [dict getdef $row occupant_id ""]] ne ""} continue
            set ts [$client message messagestore matrixRemarked $chat [dict get $row timestamp] claimed:$fp $fp]
            if {$ts ne ""} { $client message EmitMessagePatch $chat $ts }
        }
        return claimed:$fp
    }
    # The nick a room's row stands under.
    proc RowNick {row} { jid resource [dict get $row from_jid] }

    method OnForwardedKey {sender dev d c} {
        # Only from an own device the user trusts (rule 4).
        if {$sender ne [$self OwnMxid] || [dict get $d trust] ne "verified"} {
            jlog inform "matrix: a forwarded room key from $sender $dev refused"
            return
        }
        $self OnRoomKey $sender $dev $d $c 1
    }

    # An m.room_key_request: answered with the key, exported at its first
    # index, only to an own verified device; any other gets withheld. That of
    # an own device not verified (yet) is kept for when it is (KeepAsked).
    method OnKeyRequest {sender dev c} {
        set rdev [::tacky::xmpp::matrix::jval $c requesting_device_id]
        if {$dev ne "" && $rdev ne $dev} return
        if {[::tacky::xmpp::matrix::jval $c action] eq "request_cancellation" && $sender eq [$self OwnMxid]} {
            $self AskedGone $rdev [::tacky::xmpp::matrix::jval $c request_id]
        }
        if {[::tacky::xmpp::matrix::jval $c action] ne "request"} return
        set body [::tacky::xmpp::matrix::jget $c body]
        set room [::tacky::xmpp::matrix::jval $body room_id]
        set sid [::tacky::xmpp::matrix::jval $body session_id]
        set k megolm_in/$room/$sid
        if {$sender eq [$self OwnMxid] && $rdev eq [$self OwnDevice]} return
        set d [$self Get device/$sender/$rdev]
        if {![$self Has $k]} return
        if {$sender eq [$self OwnMxid] && [dict getdef $d trust unverified] eq "unverified"} {
            $self KeepAsked $rdev $room $sid [::tacky::xmpp::matrix::jval $c request_id]
        }
        if {$d eq ""} return
        set rec [$self Get $k]
        if {$sender ne [$self OwnMxid] || [dict get $d trust] ne "verified"} {
            $self ToDevice m.room_key.withheld [list [list $sender $rdev \
                [::tacky::xmpp::matrix::withheld $room $sid [dict get $rec sender_key] m.unauthorised]]]
            return
        }
        # A backup's copy is not forwarded: our device would take it as a
        # verified device's forward (OnForwardedKey) and vouch for it. The
        # other device restores it from the backup itself.
        if {[dict getdef $rec backup 0]} {
            $self ToDevice m.room_key.withheld [list [list $sender $rdev \
                [::tacky::xmpp::matrix::withheld $room $sid [dict get $rec sender_key] m.unavailable]]]
            return
        }
        set h [::tacky::olm inbound from_bytes [binary decode base64 [dict get $rec pickle]]]
        set exp [::tacky::olm inbound export $h [::tacky::olm inbound first_index $h]]
        ::tacky::olm inbound free $h
        set fwd [::tacky::xmpp::matrix::forwarded_room_key $room $sid $exp \
            [dict get $rec sender_key] [dict get $rec ed25519]]
        $self SendOlm [list $sender $rdev] m.forwarded_room_key $fwd ""
    }

    # The request of our own device DEV, not verified, for a session held
    # here: answered when DEV is verified (OwnVerified), never before. At most
    # ASKED_MAX are kept, ASKED_DEV of one device, ASKED_KEEP_MS long, the
    # oldest let go first, a tenth more than are over at a time.
    method KeepAsked {dev room sid rid} {
        if {$dev eq "" || [string first / $dev] >= 0} return
        set now [tacky::clock milliseconds]
        set ops [list [$self PutOp asked/$dev/$room/$sid [dict create at $now id $rid]]]
        foreach {max pat} [list $::tacky::xmpp::client::matrix::ASKED_DEV asked/$dev/* \
                $::tacky::xmpp::client::matrix::ASKED_MAX asked/*] {
            set ks [$self Keys $pat]
            if {[llength $ks] <= $max} continue
            set ages [lsort -integer -index 0 [lmap k $ks { list [dict get [$self Get $k] at] $k }]]
            set drop [expr {[llength $ks] - $max + $max / 10}]
            foreach e $ages {
                lassign $e at k
                if {[incr drop -1] < 0 && $now - $at < $::tacky::xmpp::client::matrix::ASKED_KEEP_MS} break
                lappend ops [$self DelOp $k]
            }
        }
        $store commit $ops
    }
    # The stamp of the newest message that waits in the pending/ row K.
    method WaitsSince {k} {
        set newest 0
        foreach e [dict getdef [$self Get $k] events {}] {
            set row [$client message messagestore rowByTarget {*}$e]
            if {$row ne ""} { set newest [expr {max($newest, [dict get $row timestamp])}] }
        }
        return $newest
    }

    # DEV withdrew its request ID.
    method AskedGone {dev id} {
        foreach k [$self Keys asked/$dev/*] {
            if {$id ne "" && [dict get [$self Get $k] id] eq $id} { $self Del $k }
        }
    }

    # Our device DEV has become verified, at SINCE: what it asked for is
    # answered, and what waits here for a key and was not asked for since is
    # asked for anew, of it too.
    method OwnVerified {dev since} {
        $self AnswerAsked $dev
        $self AskAnew $since
        $self AskDue
    }

    # What waits for a key and was asked for before SINCE is due at once, as
    # if never asked for. With no SINCE (a session's start): when the library
    # is another version than the one that asked, or a device of ours is
    # verified now that was not asked, the account's row says which; a
    # person opens a new version, or verifies a device, and looks just then.
    method AskAnew {{since ""}} {
        set now [list [::tacky_disco::SoftwareVersion] [lsort [$self KeyHolders]]]
        lassign $now version holders
        set as [$self A asked_as]
        if {$as ne $now} { $self SetA asked_as $now }
        if {$since eq ""} {
            lassign $as before asked
            if {$version eq $before && ![llength [lmap d $holders { if {$d in $asked} continue; set d }]]} return
            set since [tacky::clock milliseconds]
        }
        set ops {}
        foreach k [$self Keys pending/*] {
            set p [$self Get $k]
            set at [dict getdef $p requested_at 0]
            if {$at >= $since || ($at == 0 && [dict getdef $p tries 0] == 0)} continue
            lappend ops [$self PutOp $k [dict replace $p requested_at 0 tries 0]]
        }
        if {[llength $ops]} { $store commit $ops }
    }

    # The next few kept requests of DEV answered, a pause between: the first
    # alone, whose Olm session the others go by.
    method AnswerAsked {dev} {
        if {!$Live || [dict exists $Answering $dev]} return
        set d [$self Get device/[$self OwnMxid]/$dev]
        if {[dict getdef $d trust ""] ne "verified"} return
        set n [expr {[llength [$self Keys olm/[dict get $d curve25519]/*]]
            ? $::tacky::xmpp::client::matrix::ANSWER_BATCH : 1}]
        set ks [lrange [$self Keys asked/$dev/*] 0 $n-1]
        if {![llength $ks]} return
        set old [expr {[tacky::clock milliseconds] - $::tacky::xmpp::client::matrix::ASKED_KEEP_MS}]
        foreach k $ks {
            regexp {^asked/[^/]*/([^/]*)/(.*)$} $k -> room sid
            set at [dict get [$self Get $k] at]
            $self Del $k
            if {$at < $old} continue
            $self OnKeyRequest [$self OwnMxid] $dev \
                [::tacky::xmpp::matrix::room_key_request request "" $dev $room $sid]
        }
        dict set Answering $dev 1
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after $::tacky::xmpp::client::matrix::ANSWER_PAUSE_MS [mymethod AnswerMore $dev]]
    }
    method AnswerMore {dev} {
        dict unset Answering $dev
        $self AnswerAsked $dev
    }
    # Our devices whose kept requests are being answered.
    variable Answering {}

    # An m.room_key.withheld: the placeholders of that session say why --
    # taken only from the session's sender (a device of SENDER's owns the
    # sender key the placeholders wait under) or from ourselves (our own
    # devices answer our key requests), and in the code's own words, never
    # the peer's free text (AUDIT-B B10: anyone who knew a session id could
    # write into another's placeholders). A sender not known yet is asked
    # first (QUERIED 1 after that).
    method OnWithheld {sender c {queried 0}} {
        set room [::tacky::xmpp::matrix::jval $c room_id]
        set sid [::tacky::xmpp::matrix::jval $c session_id]
        set code [::tacky::xmpp::matrix::jval $c code]
        set k pending/$room/$sid
        set p [$self Get $k]
        if {$p eq ""} return
        set sk [::tacky::xmpp::matrix::jval $c sender_key]
        set want [dict getdef $p sender_key ""]
        if {$sk ne "" && $want ne "" && $sk ne $want} {
            jlog inform "matrix: a withheld from $sender names another sender key; ignored"
            return
        }
        if {$sender ne [$self OwnMxid] && $want ne ""
                && ![llength [$self DeviceByCurve $sender $want]]} {
            if {!$queried} {
                $self Query [list $sender] [mymethod OnWithheldQueried $sender $c]
            } else {
                jlog inform "matrix: a withheld from $sender, not the session's sender, ignored"
            }
            return
        }
        if {$sender ne [$self OwnMxid] && $want eq "" && ![$self WroteWaiting $sender $p]} {
            jlog inform "matrix: a withheld from $sender, who wrote no line that waits for the session, ignored"
            return
        }
        dict set p withheld [dict create code $code reason ""]
        $self Put $k $p
        set text [WithheldText $code ""]
        set word [WithheldCode $code]
        foreach e [dict getdef $p events {}] {
            lassign $e chat evid
            $self PlaceholderText $chat $evid $text
            $client emit matrix <DecryptFailed> -jid $chat -reason withheld -code withheld \
                -withheld $word -text $text
        }
    }

    # Whether a line that waits in the pending/ row P is MXID's: asked where
    # its event named no sender key to know the session's sender by.
    method WroteWaiting {mxid p} {
        foreach e [dict getdef $p events {}] {
            lassign $e chat evid
            set row [$client message messagestore rowByTarget $chat $evid]
            if {$row ne "" && [$self RowMxid $chat $row] eq $mxid} { return 1 }
        }
        return 0
    }

    method OnWithheldQueried {sender c ok} {
        $self OnWithheld $sender $c 1
    }

    # An m.room_key.withheld code as <DecryptFailed>'s `withheld`: the
    # spec's code as it came (m.blacklisted, m.unverified, m.unauthorised,
    # m.unavailable, m.no_olm, or one of a later spec), "" for none or for
    # anything that is no such word (peer data: letters, digits, . _ only).
    proc WithheldCode {code} {
        if {[string length $code] <= 64 && [regexp {^[A-Za-z0-9._]+$} $code]} { return $code }
        return ""
    }

    proc WithheldText {code reason} {
        set why [dict getdef {
            m.blacklisted "the sender's device has blocked this device"
            m.unverified "the sender shares keys with verified devices only"
            m.unauthorised "this device may not have the key"
            m.unavailable "the key is not available"
            m.no_olm "the sender's device has no secure channel to this device"
        } $code "the sender's device did not share it"]
        return "The key to this message was withheld: $why."
    }

    # =====================================================================
    # Placeholders and key requests (rule 2)
    # =====================================================================

    # A placeholder of chat CHAT for event EVID waiting for (room, sid).
    method AddPending {room sid chat evid senderKey} {
        set k pending/$room/$sid
        set p [$self Get $k]
        if {$p eq ""} {
            # At most PENDING_MAX sessions wait per sender key in a room
            # (AUDIT-B B20: a member's random session ids filled the store
            # and fanned out key requests); the row stays a placeholder.
            set n 0
            foreach pk [$self Keys pending/$room/*] {
                if {[dict getdef [$self Get $pk] sender_key ""] eq $senderKey} { incr n }
            }
            if {$n >= $::tacky::xmpp::client::matrix::PENDING_MAX} {
                jlog inform "matrix: too many sessions wait for their key from one sender in $room; one more not asked for"
                # (Looked for again once some have come, Refile.)
                if {[$self Get refiled] eq "1"} {
                    $self Put refiled [expr {[tacky::clock milliseconds] + $::tacky::xmpp::client::matrix::REFILE_AGAIN_MS}]
                }
                return
            }
            set p [dict create events {} requested_at 0 tries 0 request_id "" sender_key $senderKey withheld ""]
        }
        set events [dict get $p events]
        if {[list $chat $evid] ni $events} { lappend events [list $chat $evid] }
        dict set p events $events
        $self Put $k $p
        $self MaybeRequest $room $sid
    }

    # An m.room_key_request to our own verified devices, at most once per
    # KEYREQ_MS a session (FORCE 1: now); one that may not go yet goes with
    # AskDue.
    method MaybeRequest {room sid {force 0}} {
        set k pending/$room/$sid
        set p [$self Get $k]
        if {$p eq ""} return
        # The account's key backup, when it has one, is asked too.
        $Backup Wanted $room $sid
        if {$force} {
            dict set p requested_at 0
            dict set p tries 0
            if {$p ne [$self Get $k]} { $self Put $k $p }
        }
        if {[$self AskAgainAt $p] > [tacky::clock milliseconds]} return
        $self Ask $room $sid
    }

    # When the session of the pending record P may be asked for again (ms).
    method AskAgainAt {p} {
        set at [dict getdef $p requested_at 0]
        if {!$at} { return 0 }
        set n [expr {max([dict getdef $p tries 1], 1)}]
        expr {$at + ($::tacky::xmpp::client::matrix::KEYREQ_MS << min($n - 1, $::tacky::xmpp::client::matrix::KEYREQ_TRIES))}
    }

    # Our own verified devices but this one.
    method KeyHolders {} {
        set out {}
        foreach {dev d} [$self DevicesOf [$self OwnMxid]] {
            if {$dev eq [$self OwnDevice] || [dict get $d trust] ne "verified"} continue
            lappend out $dev
        }
        return $out
    }

    # The request written: 1, or 0 when it may not go now (no stream, nobody
    # to ask, or KEYREQ_PER_MIN of them in the last minute already).
    method Ask {room sid} {
        set now [tacky::clock milliseconds]
        set KeyReqs [lmap t $KeyReqs { if {$now - $t >= 60000} continue; set t }]
        if {!$Live || [llength $KeyReqs] >= $::tacky::xmpp::client::matrix::KEYREQ_PER_MIN} { return 0 }
        set targets [$self KeyHolders]
        if {![llength $targets]} { return 0 }
        lappend KeyReqs $now
        set k pending/$room/$sid
        set p [$self Get $k]
        set rid [dict get $p request_id]
        if {$rid eq ""} { set rid [::tacky::xmpp::matrix::txn_id] }
        dict set p request_id $rid
        dict set p requested_at $now
        dict set p tries [expr {[dict getdef $p tries 0] + 1}]
        $self Put $k $p
        set c [::tacky::xmpp::matrix::room_key_request request $rid [$self OwnDevice] \
            $room $sid [dict get $p sender_key]]
        $self ToDevice m.room_key_request [lmap dev $targets { list [$self OwnMxid] $dev $c }]
        return 1
    }

    # The requests due go, those never asked for first, the newest message's
    # before an older one's, then those asked for longest ago, while
    # KEYREQ_PER_MIN lets them; the next minute's go with Tick.
    method AskDue {} {
        if {!$Live || ![$self KeyCount pending] || ![llength [$self KeyHolders]]} return
        set now [tacky::clock milliseconds]
        set due {}
        foreach k [$self Keys pending/*] {
            set p [$self Get $k]
            if {[dict getdef $p tries 0] >= $::tacky::xmpp::client::matrix::KEYREQ_TRIES
                    || [$self AskAgainAt $p] > $now} continue
            lappend due [list [dict getdef $p requested_at 0] $k 0]
        }
        if {[llength $due] > 1} {
            set due [lmap e $due {
                lset e 2 [if {[lindex $e 0]} {string cat 0} else {$self WaitsSince [lindex $e 1]}]
            }]
            set due [lsort -integer -index 0 [lsort -integer -decreasing -index 2 $due]]
        }
        foreach e $due {
            regexp {^pending/([^/]*)/(.*)$} [lindex $e 1] -> room sid
            if {![$self Ask $room $sid]} return
        }
    }

    # When the key requests of the last minute went.
    variable KeyReqs {}

    # The key came: the request of the pending record P withdrawn.
    method Cancel {p} {
        if {$p eq "" || [dict get $p request_id] eq ""} return
        set c [::tacky::xmpp::matrix::room_key_request request_cancellation \
            [dict get $p request_id] [$self OwnDevice]]
        $self ToDevice m.room_key_request [lmap dev [$self KeyHolders] { list [$self OwnMxid] $dev $c }]
    }

    # Every placeholder of (room, sid) decrypted in place. Those from before
    # the first index of the key held go on waiting for an earlier one.
    method Opened {room sid} {
        set events {}
        set was ""
        foreach k [list pending/$room/$sid pending//$sid] {
            set p [$self Get $k]
            if {$p eq ""} continue
            if {$was eq ""} { set was $p }
            $self Del $k
            lappend events {*}[dict getdef $p events {}]
        }
        set early {}
        foreach e $events {
            lassign $e chat evid
            if {[catch {$self DecryptInPlace $chat $evid} r]} {
                jlog inform "matrix: a placeholder of $chat stays: $r"
            } elseif {$r eq "early"} {
                lappend early $e
            }
        }
        if {[llength $early]} {
            set k pending/$room/$sid
            set p [$self Get $k]
            if {$p eq ""} { set p $was }
            set held {}
            if {[$self Has $k]} { set held [dict get $p events] }
            $self Put $k [dict replace $p withheld "" events [lsort -unique [concat $held $early]]]
        } elseif {[llength $events]} {
            $self RefileSoon
        }
    }

    # ---- lines that wait for a key nobody is asked for ------------------------

    # Placeholders of the store that no pending/ row names: those an older
    # version forgot (a line from before the first index of the key it had),
    # and those over PENDING_MAX. Looked for once an account, and again after
    # a line was over the bound (REFILE_AGAIN_MS later), some way into a
    # session, a few at a time.
    method RefileSoon {} {
        set at [$self Get refiled 0]
        if {!$Live || $RefileTimer ne "" || $at eq "1" || [tacky::clock milliseconds] < $at} return
        set RefileTimer [tacky::clock after $::tacky::xmpp::client::matrix::REFILE_MS [mymethod Refile]]
    }
    variable RefileTimer ""

    method Refile {} {
        set RefileTimer ""
        if {!$Live || ![$self Enabled] || [catch {$client message messagestore matrixWaiting} rows]} return
        $self Put refiled 1
        set Refiled {}
        $self RefileNext $rows
    }
    method RefileNext {rows} {
        set RefileTimer ""
        if {!$Live} { $self Put refiled 0; return }
        set n [expr {2 * $::tacky::xmpp::client::matrix::REFILE_BATCH}]
        foreach {chat ts} [lrange $rows 0 $n-1] {
            if {[catch {$self RefileOne $chat $ts} err]} {
                jlog debug "matrix: a line of $chat that waits for its key was not filed: $err"
            }
        }
        set rows [lrange $rows $n end]
        if {[llength $rows]} {
            set RefileTimer [tacky::clock after 20 [mymethod RefileNext $rows]]
        } else {
            set Refiled {}
        }
    }
    # {chat id} of the pass under way: the lines of one id are judged together.
    variable Refiled {}
    method RefileOne {chat ts} {
        set row [$client message messagestore rowAt $chat $ts]
        if {$row eq "" || [dict get $row unreadable] ne "matrix_key"} return
        set stanza [::tacky::core::xml::parse [dict get $row raw_xml]]
        set f [$self EventFacts $stanza [EventNode $stanza]]
        if {[$self NativeEvent $stanza]} {
            # (The placeholder kept the event's id, as DecryptInPlace has it.)
            set oid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
            if {[string index $oid 0] eq "\$"} { set oid [string range $oid 1 end] }
            if {$oid eq ""} { set oid [xsearch $stanza -get @id] }
            set f [$self NativeFill $stanza $chat $f $oid]
            if {$f eq ""} return
        }
        set b [::tacky::xmpp::matrix::megolm_body [dict get $f content]]
        set sid [dict get $b session_id]
        set room [dict get $f room]
        if {$room eq ""} { set room [dict getdef $JidRoom [Bare $chat] ""] }
        if {$room eq ""} { set room [$self RoomOfSession $sid] }
        set id [dict get $f id]
        if {$id eq ""} { set id [dict get $row own_id] }
        if {$id eq "" || [dict exists $Refiled [list $chat $id]]} return
        dict set Refiled [list $chat $id] 1
        $self WaitFor $room $sid $chat $id [dict get $b sender_key]
    }

    # =====================================================================
    # Rooms: <room-info/>, <encryption/>
    # =====================================================================

    # The room's facts from a <room-info/> into room/<id>; answers the id,
    # "" for none. An answer with no <room-info/> at all (a gateway that
    # answers <encryption/> with an empty result) names no room, as one
    # with no id does.
    method TakeRoomInfo {chat ri} {
        if {$ri eq ""} { return "" }
        set id [xsearch $ri -get @id]
        if {$id eq ""} { return "" }
        if {![$self IsMatrix $chat] || ![$self RoomIsChats $id $chat]} {
            jlog inform "matrix: a <room-info/> of $chat naming the room of another chat refused"
            return ""
        }
        set old [$self Get room/$id]
        set members [dict create]
        set powers [dict create]
        xsearch $ri member -script m {
            set mx [xsearch $m -get @id]
            if {$mx ne ""} {
                dict set members $mx [xsearch $m -get @membership]
                set p [xsearch $m -get @power]
                if {[string is entier -strict $p]} { dict set powers $mx $p }
            }
        }
        set redact [xsearch $ri -get @redact]
        if {![string is entier -strict $redact]} { set redact "" }
        set alg [xsearch $ri -get @encryption]
        set r [dict create jid [Bare $chat] direct [expr {[xsearch $ri -get @direct] eq "1"}] \
            version [xsearch $ri -get @version] \
            encrypted [expr {$alg ne "" || [dict getdef $old encrypted 0]}] \
            algorithm [if {$alg ne ""} {string cat $alg} else {dict getdef $old algorithm ""}] \
            rotation_period_ms [xsearch $ri -get @rotation_period_ms] \
            rotation_period_msgs [xsearch $ri -get @rotation_period_msgs] \
            power [xsearch $ri -get @power] members $members \
            powers $powers redact $redact \
            fetched_at [tacky::clock milliseconds]]
        set wasEnc [dict getdef $old encrypted 0]
        $self Put room/$id $r
        dict set r encrypted [$self RoomSealed $id [Bare $chat]]
        dict set JidRoom [Bare $chat] $id
        if {[$self A gw] eq ""} { $self SetA gw [jid domain [Bare $chat]] }
        if {$old ne "" && [dict getdef $old members {}] ne $members} {
            $self MembersMoved $id [dict getdef $old members {}] $members
        }
        if {$wasEnc != [dict get $r encrypted]} { $self EmitState [Bare $chat] }
        return $id
    }

    # A member gone (left, kicked, banned): our outbound session rotates.
    method MembersMoved {room old new} {
        set gone 0
        dict for {m st} $old {
            if {$st in {join invite} && [dict getdef $new $m leave] ni {join invite}} { set gone 1 }
        }
        if {$gone} {
            set o [$self Get megolm_out/$room]
            if {$o ne ""} {
                dict set o members_changed 1
                $self Put megolm_out/$room $o
            }
        }
        set jid [dict getdef [$self Get room/$room] jid ""]
        if {$jid ne ""} { $client emit matrix <Members> -jid $jid }
    }

    # The room of CHAT, asked of the gateway; CMD hears {ok ROOM} | {missing}
    # | {error TEXT}.
    method RoomInfo {chat cmd} {
        if {![$self IsMatrix $chat]} {
            $self NativeRoomInfo $chat $cmd
            return
        }
        dict incr InfoOut [Bare $chat]
        $self Iq get [Bare $chat] [j room-info -ns $::tacky::xmpp::client::matrix::NS] \
            [mymethod OnRoomInfo $chat $cmd]
    }
    # bare chat -> <room-info/> iqs of it awaiting their answer
    variable InfoOut {}

    method OnRoomInfo {chat cmd verdict answer} {
        set b [Bare $chat]
        if {[dict getdef $InfoOut $b 0] > 1} { dict incr InfoOut $b -1 } else { dict unset InfoOut $b }
        if {$verdict ne "ok"} {
            if {[lindex $answer 0] eq "item-not-found"} {
                {*}$cmd missing
            } else {
                {*}$cmd error [ErrorText $answer]
            }
            return
        }
        set ri [xsearch $answer room-info -ns $::tacky::xmpp::client::matrix::NS -get node]
        set id [$self TakeRoomInfo $chat $ri]
        if {$id eq ""} { {*}$cmd error "no room id"; return }
        dict set Fresh $id [tacky::clock milliseconds]
        {*}$cmd ok $id
    }

    method SetEncryption {chat cmd} {
        $self Iq set [Bare $chat] [j encryption -ns $::tacky::xmpp::client::matrix::NS \
            -algorithm $::tacky::xmpp::client::matrix::MEGOLM] [mymethod OnRoomInfo $chat $cmd]
    }

    # =====================================================================
    # Sending (routed here by message.tcl when Routes says so)
    # =====================================================================

    # message send on a Matrix chat: the row first (pending, `encryption
    # matrix`), then the plan -- the room, its members' devices, the outbound
    # session, the room key to every device that lacks it -- and the Megolm
    # event; the row is sent on the gateway's <sent/> and failed on an error.
    method Send {args} {
        array set opts {-body "" -reply_to_ts ""}
        array set opts $args
        set chat $opts(-chat)
        # stickers send's sticker (since 1.3.0): an m.sticker (SendSticker).
        if {[info exists opts(-sticker)] && $opts(-sticker) ne ""} {
            return [$self SendSticker $chat $opts(-body) $opts(-sticker)]
        }
        # Whom it names, checked before a row is made, as message.tcl `send`
        # does. A Matrix gateway's chat takes none yet.
        set mentions [$self OwnMentions $chat [CheckMentions $opts(-body) \
            [if {[info exists opts(-mentions)] && ![$self IsMatrix $chat]} {string cat $opts(-mentions)}]]]
        set row [$self OwnRow $chat $opts(-body) $opts(-reply_to_ts)]
        dict set row mentions $mentions
        set ts [dict get $row timestamp]
        set replyEvid [dict get $row reply_evid]
        # send_location's place (since 1.3.0): an m.location (LocationJob).
        set loc [if {[info exists opts(-location)]} {string cat $opts(-location)}]
        if {$loc ne ""} { dict set row location $loc }
        $client message messagestore store [list [dict remove $row reply_evid]]
        $client message HandleInsertion $chat [list $ts] 1
        if {$loc ne ""} {
            $self Enqueue $chat [$self LocationJob $ts $opts(-body) $loc $replyEvid]
        } else {
            $self Enqueue $chat [dict create kind message oid $ts body $opts(-body) reply $replyEvid]
        }
        return $ts
    }

    # The checked mentions CHECKED of a send to CHAT, each as the row keeps
    # it (message.tcl ResolveMentions).
    method OwnMentions {chat checked} {
        if {![llength $checked]} { return {} }
        $client message ResolveMentions $chat $checked
    }

    # Content C with the mentions of ours it carries (megolm-0 §6): Matrix's
    # m.mentions, and beside it each with its place in the body, which
    # Matrix has no field for.
    method PutMentions {c chat mentions} {
        if {![llength $mentions]} { return $c }
        set room [regsub {\?join$} $chat {}]
        set users {}
        set all 0
        foreach m $mentions {
            if {[dict getdef $m kind ""] eq "everyone"} { set all 1; continue }
            set who [dict getdef $m jid ""]
            if {$who eq "" && [MentionUriInRoom [dict get $m uri] $room]
                    && ![catch {$client muc MentionIds $room [jid resource [MentionUriJid [dict get $m uri]]]} ids]} {
                set who [lindex $ids 1]
            }
            if {$who eq "" || [catch {$self MxidOfJid [jid norm [jid bare $who]]} mxid] || $mxid eq ""} continue
            if {$mxid ni $users} { lappend users $mxid }
        }
        set mm [::tacky::xmpp::matrix::jobj]
        if {[llength $users]} {
            set mm [::tacky::xmpp::matrix::jput $mm user_ids [::tacky::xmpp::matrix::StrArr $users]]
        }
        if {$all} { set mm [::tacky::xmpp::matrix::jput $mm room [::tacky::xmpp::matrix::jbool 1]] }
        set c [::tacky::xmpp::matrix::jput $c m.mentions $mm]
        ::tacky::xmpp::matrix::jput $c $::tacky::xmpp::client::matrix::F_MENTIONS \
            [::tacky::xmpp::matrix::jarr {*}[lmap m $mentions {
                ::tacky::xmpp::matrix::jobj {*}[concat {*}[lmap k {begin end uri kind jid occupant_id role} {
                    if {[dict getdef $m $k ""] eq ""} continue
                    list $k [if {$k in {begin end}} {
                        ::tacky::xmpp::matrix::jint [dict get $m $k]
                    } else {
                        ::tacky::xmpp::matrix::jstr [dict get $m $k]
                    }]
                }]]
            }]]
    }

    # The nodes of whom content C names, over BODY as it is shown (SHIFT
    # characters of ours before it), as an ordinary message carries them: a
    # peer's word, so each is held to what a send of ours may say and one
    # that is not is left out. At most 64, as message.tcl reads.
    method MentionKids {c body {shift 0}} {
        set listed [::tacky::xmpp::matrix::jlist [::tacky::xmpp::matrix::jget $c $::tacky::xmpp::client::matrix::F_MENTIONS]]
        set out {}
        foreach el [lrange $listed 0 63] {
            if {[::tacky::xmpp::matrix::jkind $el] ne "object"} continue
            set m [dict create]
            foreach k {begin end uri kind jid occupant_id role} {
                set v [::tacky::xmpp::matrix::jval $el $k]
                if {$v ne ""} { dict set m $k $v }
            }
            if {![catch {CheckMentions $body [list $m]} ok]} {
                lassign $ok m
                if {![dict exists $m kind] && ([dict exists $m jid] || [dict exists $m occupant_id])} { dict set m kind user }
                lappend out $m
            }
        }
        if {[llength $listed]} { return [MentionNodes $out $shift] }
        # Another implementation's, with no places: whom alone.
        set kids {}
        set mm [::tacky::xmpp::matrix::jget $c m.mentions]
        foreach u [lrange [::tacky::xmpp::matrix::jlist [::tacky::xmpp::matrix::jget $mm user_ids]] 0 62] {
            if {[::tacky::xmpp::matrix::jkind $u] ne "string"
                    || [catch {::tacky::xmpp::megolm::user_jid [::tacky::xmpp::matrix::jval $u]} who] || $who eq ""} continue
            lappend kids [Node mention [dict create jid $who] {} "" urn:xmpp:mentions:0]
        }
        if {[::tacky::xmpp::matrix::jval $mm room] eq "true"} {
            lappend kids [Node mention {mentions urn:xmpp:mentions:0#channel} {} "" urn:xmpp:mentions:0]
        }
        return $kids
    }

    # The job of our location LOC (send_location's dict {lat lon accuracy
    # text description}) under the row OID saying BODY: an m.location whose
    # geo_uri is the place's RFC 5870 URI, MSC3488's
    # org.matrix.msc3488.location beside it with the place's name.
    method LocationJob {oid body loc reply} {
        dict create kind location oid $oid body $body geo [GeoUri $loc] \
            description [dict getdef $loc description ""] reply $reply
    }

    # message.tcl's words for what it refuses, as the errorcode's last word.
    # A file and an album are carried since phase 2 (SendFile), a reaction
    # since 1.2.0 (React): message.tcl routes them here, so they are not
    # refused.
    method RefuseWrite {what} {
        if {$what in {"a file" "an album" "a reaction"}} return
        set word [dict getdef {"a reaction" reaction "an album" album forwarding forward
            "a file" file} $what $what]
        return -code error -errorcode [list MATRIX REFUSED $word] \
            "$what is not available in an encrypted Matrix chat yet"
    }

    # The wire id a row is known by.
    proc RowId {row} {
        foreach k {server_id origin_id own_id} {
            if {[dict get $row $k] ne ""} { return [dict get $row $k] }
        }
        return ""
    }

    # The Matrix event id of a stored row: an incoming row's origin-id, our
    # own send's alias from the gateway's <sent/>; "" when not known.
    method EventOf {chat row} {
        foreach k {origin_id server_id own_id} {
            set v [dict get $row $k]
            if {[string index $v 0] eq "\$"} { return $v }
        }
        set own [dict get $row own_id]
        if {$own ne ""} {
            foreach a [$client message messagestore aliasesOf $chat $own] {
                if {[string index $a 0] eq "\$"} { return $a }
            }
            # Our message another device sent, its event id told by a
            # <sent/> before this row's chat was known (OwnEventId).
            if {[dict exists $EvOf $own]} {
                set evid [lindex [dict get $EvOf $own] 1]
                $self OwnAlias [Bare $chat] $own $evid
                return $evid
            }
            # Between XMPP accounts our event's id is its XMPP id's
            # (megolm-0 §6), whatever was heard of it.
            if {![$self IsMatrix $chat]} { return [::tacky::xmpp::megolm::event_id $own] }
        }
        return ""
    }

    # message.tcl RetrySend: the same id again, re-encrypted, and after it
    # what an earlier process still had to say about it (KeptGo).
    method Resend {msg} {
        set chat [dict get $msg chat_jid]
        $self ResendLine $msg
        if {[$self KeyCount job]} {
            $self KeptGo $chat
            $self Pump $chat
        }
    }
    method ResendLine {msg} {
        set chat [dict get $msg chat_jid]
        set oid [dict get $msg own_id]
        foreach job [dict getdef $SendQ $chat {}] {
            if {[dict get $job oid] eq $oid} return
        }
        set row [$client message messagestore rowByOwnId $chat $oid]
        if {$row eq "" || [dict get $row server_status] ne "pending"} return
        set reply ""
        if {[dict get $row reply_id] ne "" && [string index [dict get $row reply_id] 0] eq "\$"} {
            set reply [dict get $row reply_id]
        }
        if {[dict getdef $row location ""] ne ""} {
            $self Enqueue $chat [$self LocationJob $oid [dict get $row body] [dict get $row location] $reply]
            return
        }
        if {[llength [dict getdef $row attachments {}]]} {
            set content [$self ContentOfRow $row]
            if {$content ne ""} {
                $self Enqueue $chat [dict create kind file oid $oid content $content reply $reply \
                    etype [expr {[dict getdef $row sticker 0] ? "m.sticker" : "m.room.message"}]]
            }
            return
        }
        $self Enqueue $chat [dict create kind message oid $oid body [dict get $row body] reply $reply]
    }

    # message edit on a Matrix chat: an m.replace of our message, applied
    # here at once (its prior form kept as a revision).
    method Edit {args} {
        array set opts $args
        set chat $opts(-chat)
        set row [$client message messagestore rowAt $chat $opts(-timestamp)]
        if {$row eq "" || [dict get $row own_id] eq ""} return
        set evid [$self EventOf $chat $row]
        set oid [tacky::clock microseconds]
        set stamp [dict create encryption matrix sender_fp ""]
        set before [$client message messagestore editStateAt $chat [dict get $row timestamp]]
        # Those the new words still have, as message.tcl `edit` keeps them.
        set mentions [KeptMentions [dict get $row body] $opts(-body) [dict get $row mentions]]
        dict set stamp columns [dict create mentions $mentions]
        set targetTs [$client message messagestore applyEditAt $chat [dict get $row timestamp] \
            $opts(-body) "" $oid $stamp local]
        if {$targetTs ne ""} { $client message EmitMessagePatch $chat $targetTs }
        $self Enqueue $chat [dict create kind edit oid $oid body $opts(-body) target $evid \
            target_oid [dict get $row own_id] mentions $mentions before $before]
    }

    # message retract on a Matrix chat: <redact/> to the gateway, then the
    # row retracted here with what it said kept (rule 1).
    method Retract {args} {
        array set opts $args
        set chat $opts(-chat)
        set row [$client message messagestore rowAt $chat $opts(-timestamp)]
        if {$row eq "" || [dict get $row kind] ne "message"} return
        set evid [$self EventOf $chat $row]
        if {$evid ne ""} {
            $self Redact $chat [dict get $row timestamp] $evid
            return
        }
        set own [dict get $row own_id]
        if {$own eq ""} {
            return -code error -errorcode {MATRIX NO_EVENT} "the message has no Matrix event id"
        }
        $self Iq get [$self OwnGateway] [j event-id -ns $::tacky::xmpp::client::matrix::NS -id $own] \
            [mymethod OnEventId $chat [dict get $row timestamp] $own]
    }

    method OnEventId {chat ts own verdict answer} {
        if {$verdict ne "ok"} {
            jlog inform "matrix: no event id for $own in $chat: [ErrorText $answer]"
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason check -code retract_unknown \
                -text "The message could not be retracted: the gateway does not know it."
            return
        }
        set evid [xsearch $answer event-id -get @event]
        if {$evid eq ""} return
        catch {$client message messagestore addAlias $chat $evid $own}
        $self Redact $chat $ts $evid
    }

    method Redact {chat ts evid} {
        if {![$self IsMatrix $chat]} {
            # megolm-0 §6: an m.room.redaction inside Megolm, and our row
            # retracted with what it said kept, once it went (Done).
            $self NativeRedact $chat $evid $ts
            return
        }
        $self Iq set [Bare $chat] [j redact -ns $::tacky::xmpp::client::matrix::NS -event $evid] \
            [mymethod OnRedacted $chat $ts]
    }

    # $ts: the stamp of the row it retracts; "" for a reaction's.
    method NativeRedact {chat evid {ts ""}} {
        $self Enqueue $chat [dict create kind event oid [tacky::clock microseconds] retracts $ts \
            type m.room.redaction content [::tacky::xmpp::matrix::jobj \
                redacts [::tacky::xmpp::matrix::jstr $evid]]]
    }

    method OnRedacted {chat ts verdict answer} {
        if {$verdict ne "ok"} {
            $self RetractRefused $chat $ts [ErrorText $answer]
            return
        }
        set t [$client message Retract $chat $ts]
        if {$t ne ""} { $client message EmitRetracted $chat $t }
    }

    # The correction or the reaction JOB did not go: undone here, as
    # message.tcl undoes one that is refused, and the host told why.
    method ChangeRefused {chat job why} {
        set ms [list $client message messagestore]
        if {[dict get $job kind] eq "edit"} {
            set change edit
            set row [{*}$ms rowByOwnId $chat [dict get $job target_oid]]
            if {$row eq ""} return
            set ts [{*}$ms revertEditAt $chat [dict get $row timestamp] [dict get $job oid] \
                [dict getdef $job before ""] [tacky::clock microseconds]]
            if {$ts eq ""} return
            $client message EmitMessagePatch $chat $ts
        } elseif {[dict getdef $job react ""] ne ""} {
            set change reaction
            lassign [dict get $job react] target key
            set row [{*}$ms rowByTarget $chat $target]
            if {$row eq ""} return
            set id [$client message ReferenceId $chat [dict get $row timestamp]]
            set own [$client message OwnReactionSenderId $chat]
            set set [{*}$ms ownReactions $chat $id $own]
            if {$key ni $set} return
            set ts [{*}$ms applyReaction $chat $id $own [$client message OwnReactionLabel $chat] 1 \
                [lsearch -all -inline -not -exact $set $key] [tacky::clock microseconds] local {} "" 1]
            if {$ts eq ""} return
            $client message EmitReactionPatch $chat $ts
        } else {
            return
        }
        jlog inform "matrix: a change of ours in $chat did not go: $why"
        $client emit message <EditRefused> -jid $chat -timestamp $ts -change $change \
            -condition delivery -error $why
    }

    # The message at $ts was not taken back: the row stands, the host told.
    method RetractRefused {chat ts why} {
        jlog inform "matrix: the redaction in $chat did not go: $why"
        $client emit message <EditRefused> -jid $chat -timestamp $ts -change retract \
            -condition delivery -error $why
    }

    # =====================================================================
    # Reactions (since 1.2.0): m.reaction, an m.annotation of an event
    # =====================================================================
    #
    # Matrix gives one emoji per event and takes one back by redacting that
    # event; XEP-0444, which message.tcl keeps, says a sender's whole set
    # at once. So react/<target> holds {mxid {key evid ...}} per target
    # event, reactev/<evid> {target mxid key attrs kids ns fp} per reaction
    # event (the stanza it came on, to say the set again when it is
    # redacted), and every change hands message.tcl the sender's set as an
    # ordinary <reactions/> node, which resolves the sender, authorizes and
    # stores it as any reaction.

    # A decrypted m.reaction: the sender's set with it, as a node; "" for
    # anything else of rel_type.
    method ReactionNode {stanza f chat c senderEd} {
        set rel [::tacky::xmpp::matrix::jget $c m.relates_to]
        if {[::tacky::xmpp::matrix::jval $rel rel_type] ne "m.annotation"} { return "" }
        set target [::tacky::xmpp::matrix::jval $rel event_id]
        set key [::tacky::xmpp::matrix::jval $rel key]
        set evid [dict get $f id]
        set mxid [dict get $f sender]
        # Our own event through a carbon names no sender: it is ours.
        if {$mxid eq "" && ![catch {jid norm [jid bare [xsearch $stanza -get @from]]} fb]
                && $fb eq [jid norm [jid bare [$client cget -jid]]]} {
            set mxid [$self OwnMxid]
        }
        if {$target eq "" || $key eq "" || $mxid eq ""} { return "" }
        if {$evid eq ""} { set evid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id] }
        if {$evid eq ""} { set evid [xsearch $stanza -get @id] }
        if {$evid eq ""} { return "" }
        # Our own devices also name our message by its XMPP id, all a device
        # that read our send through a carbon knows it by (as an edit's
        # org.tacky.replaces_xmpp_id).
        $self KnowOwnEvent [Bare $chat] $target
        set xTarget [::tacky::xmpp::matrix::jval $c org.tacky.reacts_to_xmpp_id]
        if {$xTarget ne "" && ![$self TargetIsEvent $chat $target]} { set target $xTarget }
        set kids [Kept $stanza]
        set attrs [dict get $stanza attrs]
        set ns [StanzaNs $stanza]
        set target [$self NoteReaction $target $mxid $key $evid $attrs $kids $ns $senderEd [Bare $chat]]
        set n [$self ReactionsNode $target $mxid $attrs $kids $ns $senderEd]
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    method NoteReaction {target mxid key evid attrs kids ns fp {chat ""}} {
        # Our reaction's carbon (named by its XMPP id) after the gateway
        # told its event id, or its target ours by its XMPP id once the
        # event id is a row's (OwnEventId): kept by the event ids.
        if {[dict exists $EvOf $evid]} { set evid [lindex [dict get $EvOf $evid] 1] }
        if {[dict exists $EvOf $target]} {
            set t [lindex [dict get $EvOf $target] 1]
            if {[$self TargetIsEvent $chat $t] || [$self OwnAlias $chat $target $t]} {
                if {[$self Has react/$target]} { $self RekeyTarget $target $t }
                set target $t
            }
        }
        set r [$self Get react/$target]
        set mine [dict getdef $r $mxid {}]
        if {![dict exists $mine $key]} { dict set mine $key $evid }
        dict set r $mxid $mine
        $store commit [list [$self PutOp react/$target $r] \
            [$self PutOp reactev/$evid [dict create target $target mxid $mxid key $key \
                attrs $attrs kids $kids ns $ns fp $fp chat $chat]]]
        return $target
    }

    # MXID's set on TARGET as a message.tcl node: <reactions id=TARGET/>
    # with one <reaction/> per key, on the routing it came with.
    method ReactionsNode {target mxid attrs kids ns fp} {
        set rx {}
        foreach k [dict keys [dict getdef [$self Get react/$target] $mxid {}]] {
            lappend rx [Node reaction {} {} $k]
        }
        lappend kids [Node reactions [dict create id $target] $rx "" urn:xmpp:reactions:0]
        set n [Node message $attrs $kids "" $ns]
        dict set n matrix_decrypted 1
        dict set n sender_fp $fp
        return $n
    }

    # A reaction event redacted: gone from its sender's set, the set said
    # again (later, outside the stanza being opened).
    method Unreact {chat evid} {
        set e [$self Get reactev/$evid]
        set target [dict get $e target]
        set mxid [dict get $e mxid]
        set r [$self Get react/$target]
        set mine [dict getdef $r $mxid {}]
        set key [dict get $e key]
        if {[dict getdef $mine $key ""] eq $evid} { dict unset mine $key }
        if {[dict size $mine]} { dict set r $mxid $mine } else { dict unset r $mxid }
        set ops [list [$self DelOp reactev/$evid]]
        lappend ops [expr {[dict size $r] ? [$self PutOp react/$target $r] : [$self DelOp react/$target]}]
        $store commit $ops
        $self Later DeliverNode [$self ReactionsNode $target $mxid [dict get $e attrs] \
            [dict get $e kids] [dict get $e ns] [dict get $e fp]]
    }

    method DeliverNode {node} { $client message OnMessage $node }

    # message.tcl SetReactions on an encrypted Matrix chat, our set on the
    # message at TARGETTS gone from OLD to NEW (already applied here): an
    # m.reaction for each emoji added, a redaction of our reaction event for
    # each taken back (one not yet sent is not sent, one whose event id has
    # not been told is redacted when it is: Unqueue).
    method React {chat targetTs old new} {
        set row [$client message messagestore rowAt $chat $targetTs]
        if {$row eq ""} return
        set target [$self EventOf $chat $row]
        if {$target eq ""} {
            return -code error -errorcode {MATRIX NO_EVENT} \
                "the message has no Matrix event id yet"
        }
        set mine [dict getdef [$self Get react/$target] [$self OwnMxid] {}]
        foreach k $new {
            if {$k in $old || [dict exists $mine $k]} continue
            # Wanted again before the first has an id: that one stands.
            if {[dict exists $Unwanted [list $target $k]]} { dict unset Unwanted [list $target $k]; continue }
            set c [::tacky::xmpp::matrix::jobj m.relates_to [::tacky::xmpp::matrix::jobj \
                rel_type [::tacky::xmpp::matrix::jstr m.annotation] \
                event_id [::tacky::xmpp::matrix::jstr $target] \
                key [::tacky::xmpp::matrix::jstr $k]]]
            if {[dict get $row own_id] ne ""} {
                set c [::tacky::xmpp::matrix::jput $c org.tacky.reacts_to_xmpp_id \
                    [::tacky::xmpp::matrix::jstr [dict get $row own_id]]]
            }
            $self Enqueue $chat [dict create kind event oid r[tacky::clock microseconds].[incr ReactSeq] \
                type m.reaction content $c react [list $target $k]]
        }
        foreach k $old {
            if {$k in $new} continue
            set evid [dict getdef $mine $k ""]
            if {$evid eq ""} { $self Unqueue $chat $target $k; continue }
            $self TakeBack $chat $evid
        }
    }

    # Our reaction event EVID taken back.
    method TakeBack {chat evid} {
        if {![$self IsMatrix $chat]} {
            if {[string index $evid 0] ne "\$"} { set evid [::tacky::xmpp::megolm::event_id $evid] }
            $self NativeRedact $chat $evid
            $self OnReactionRedacted $chat $evid ok ""
            return
        }
        if {[string index $evid 0] ne "\$"} {
            # Our reaction another device sent, known here by its XMPP
            # id only (the gateway's <sent/> did not reach this
            # device): its event id asked first.
            $self Iq get [$self OwnGateway] [j event-id -ns $::tacky::xmpp::client::matrix::NS -id $evid] \
                [mymethod OnReactionEventId $chat $evid]
            return
        }
        $self Iq set [Bare $chat] [j redact -ns $::tacky::xmpp::client::matrix::NS -event $evid] \
            [mymethod OnReactionRedacted $chat $evid]
    }

    # Our reaction KEY to TARGET, no event of which is known yet, taken back:
    # out of the queue where it still waits, else once its event has an id
    # (OwnReactionSent). 1 when there is one on its way.
    method Unqueue {chat target key} {
        set q [dict getdef $SendQ $chat {}]
        set i -1
        foreach job $q {
            incr i
            if {[dict getdef $job react ""] ne [list $target $key]} continue
            if {$i > 0 || ![dict getdef $SendBusy $chat 0]} {
                dict set SendQ $chat [lreplace $q $i $i]
                $self Del job/[dict get $job oid]
                return 0
            }
            dict set Unwanted [list $target $key] 1
            return 1
        }
        dict for {oid o} $Outstanding {
            if {[lindex $o 3] eq [list $target $key]} { dict set Unwanted [list $target $key] 1; return 1 }
        }
        return 0
    }
    # {target key} -> 1: a reaction of ours on its way that is not wanted any
    # more.
    variable Unwanted {}

    method OnReactionEventId {chat oid verdict answer} {
        set evid [if {$verdict eq "ok"} {xsearch $answer event-id -get @event}]
        if {[string index $evid 0] ne "\$"} {
            jlog inform "matrix: taking a reaction back in $chat: the gateway does not know $oid"
            return
        }
        $self OwnEventId [Bare $chat] $oid $evid
        $self Iq set [Bare $chat] [j redact -ns $::tacky::xmpp::client::matrix::NS -event $evid] \
            [mymethod OnReactionRedacted $chat $evid]
    }
    variable ReactSeq 0

    # The gateway's <sent/> for a reaction of ours: its event id kept.
    method OwnReactionSent {chat target key evid} {
        lassign [$self Addressing $chat] mtype to
        set attrs [dict create from [$client cget -jid] to $to type $mtype]
        $self NoteReaction $target [$self OwnMxid] $key $evid $attrs {} jabber:client "" [Bare $chat]
        if {[dict exists $Unwanted [list $target $key]]} {
            dict unset Unwanted [list $target $key]
            $self TakeBack $chat $evid
        }
    }

    method OnReactionRedacted {chat evid verdict answer} {
        if {$verdict ne "ok"} {
            jlog inform "matrix: taking a reaction back in $chat was refused: [ErrorText $answer]"
            return
        }
        if {![$self Has reactev/$evid]} return
        set e [$self Get reactev/$evid]
        set target [dict get $e target]
        set r [$self Get react/$target]
        set me [$self OwnMxid]
        set mine [dict getdef $r $me {}]
        dict unset mine [dict get $e key]
        if {[dict size $mine]} { dict set r $me $mine } else { dict unset r $me }
        $store commit [list [$self DelOp reactev/$evid] \
            [expr {[dict size $r] ? [$self PutOp react/$target $r] : [$self DelOp react/$target]}]]
    }

    # =====================================================================
    # Files (phase 2): EncryptedFile over the account's upload store
    # =====================================================================

    # message send_file on an encrypted Matrix chat (message.tcl routes it
    # here, as it routes a Telegram secret chat's to mtproto): the row first
    # (uploading, the local path on its attachment, as any share), then the
    # file -- and the thumbnail the host gave, when any -- AES-256-CTR
    # encrypted under a fresh key to a temporary file (the protocol
    # package's encrypt_file: the Matrix EncryptedFile), uploaded as plain
    # bytes to the account's own upload service, named by an mxc the gateway
    # mints for that url (<media-id/>), and sent as an m.image, m.file,
    # m.audio or m.video whose EncryptedFile rides inside the Megolm
    # plaintext (a job of kind file). The row's attachment url is the mxc
    # with the key, iv and hash in its fragment (media_url), which is how
    # this device and the account's others fetch it back (FetchFile); the
    # gateway never sees a key and the store holds ciphertext alone.
    method SendFile {args} {
        array set opts {-chat "" -path "" -url "" -name "" -size "" -mime "" -thumb "" -thumb-width 0
            -thumb-height 0 -kind "" -duration 0 -width 0 -height 0 -desc "" -thread "" -thread_parent ""
            -caption "" -reply_to_ts "" -mentions {}}
        array set opts $args
        set chat $opts(-chat)
        if {$opts(-path) eq ""} {
            return -code error -errorcode {MATRIX REFUSED file} \
                "a file without a path cannot be encrypted for a Matrix chat"
        }

        if {![file isfile $opts(-path)] || [file size $opts(-path)] == 0} {
            error "send_file: the file is empty or not readable: [file tail $opts(-path)]"
        }
        set att [ShareAttachment -path $opts(-path) -name $opts(-name) -mime $opts(-mime) \
            -thumb $opts(-thumb) -thumb-width $opts(-thumb-width) -thumb-height $opts(-thumb-height) \
            -kind $opts(-kind) -duration $opts(-duration) -width $opts(-width) \
            -height $opts(-height) -desc $opts(-desc)]
        if {$opts(-mime) ne ""} { dict set att mime $opts(-mime) }
        if {$opts(-name) ne ""} { dict set att name $opts(-name) }
        # A caption (send_file -caption, an album's last file) is Matrix's
        # own since 1.3.0 (MSC2530, spec v1.10): the file event's body, its
        # name the filename, and the row's body here; a reply goes on that
        # event. Until 1.2 it was a text of its own after the file.
        set caption [string trim $opts(-caption)]
        set mentions [$self OwnMentions $chat [CaptionMentions $opts(-caption) $caption \
            [if {![$self IsMatrix $chat]} {string cat $opts(-mentions)}]]]
        set row [$self OwnRow $chat $caption $opts(-reply_to_ts)]
        dict set row mentions $mentions
        set ts [dict get $row timestamp]
        dict set row server_status uploading
        dict set row attachments [list [dict replace $att url ""]]
        dict set row thread $opts(-thread)
        dict set row thread_parent $opts(-thread_parent)
        $client message messagestore store [list [dict remove $row reply_evid]]
        $client message HandleInsertion $chat [list $ts] 1
        # Its place in the chat's queue is taken now (the job waits for its
        # content), so what is sent after it follows it on the wire.
        $self Enqueue $chat [dict create kind file oid $ts content "" reply [dict get $row reply_evid]]
        $self FileJob $chat $ts $att $opts(-path)
        return $ts
    }

    # A row of ours for CHAT saying BODY, pending, in reply to the row at
    # REPLYTS ("" for none): its reply_evid the event id the reply names
    # ("" when it names none), which is no column.
    method OwnRow {chat body replyTs} {
        set ts [tacky::clock microseconds]
        set me [$client cget -jid]
        set row [dict create timestamp $ts chat_jid $chat \
            from_jid [jid norm [jid bare $me]] from_resource [jid resource $me] body $body \
            server_id "" own_id $ts origin_id $ts reply_id "" reply_to "" raw_xml "" \
            server_status pending encryption matrix sender_fp "" fail_reason "" reply_evid ""]
        if {$replyTs ne ""} {
            set target [$client message messagestore rowAt $chat $replyTs]
            if {$target ne ""} {
                set evid [$self EventOf $chat $target]
                dict set row reply_evid $evid
                dict set row reply_id [if {$evid ne ""} {string cat $evid} else {RowId $target}]
                dict set row reply_to [dict get $target from_jid]
            }
        }
        return $row
    }

    # stickers send on an encrypted Matrix chat (message send's -sticker
    # {pack ID attachment ATT}, NAME the sticker's): an m.sticker event
    # whose picture is an EncryptedFile as any file's (the picture's bytes,
    # held here or fetched from its url once, encrypted and uploaded),
    # body the sticker's name, info its type, size and dimensions. The row
    # is a sticker row of ours (sticker 1, its pack), its attachment the
    # mxc once up, the local copy its path.
    method SendSticker {chat name sticker} {
        set att [dict get $sticker attachment]
        dict set att type image
        set row [$self OwnRow $chat $name ""]
        set ts [dict get $row timestamp]
        dict set row server_status uploading
        dict set row attachments [list $att]
        dict set row sticker 1
        dict set row sticker_pack [dict getdef $sticker pack ""]
        $client message messagestore store [list [dict remove $row reply_evid]]
        $client message HandleInsertion $chat [list $ts] 1
        $self Enqueue $chat [dict create kind file oid $ts content "" etype m.sticker]
        $self Fetched $chat $ts $att [dict getdef $att url ""] "" m.sticker
        return $ts
    }

    # The bytes of URL for the file job of row TS (a sticker's picture, a
    # forwarded file): where the device holds them (file plain_copy), else
    # downloaded once; then a copy of the row's own (the cache's may be
    # swept), named NAME (the url's file name when ""), encrypted and sent
    # as a file job of event type ETYPE is.
    method Fetched {chat ts att url name etype args} {
        if {[catch {$client file plain_copy -url $url} held] || ![file isfile $held]} {
            if {[llength $args]} {
                $self FailFile $chat $ts "the file is not here"
            } elseif {[catch {$client file download -url $url \
                    -command [mymethod Fetched $chat $ts $att $url $name $etype done] \
                    -onerror [mymethod FailFile $chat $ts]} err]} {
                $self FailFile $chat $ts "the file could not be fetched: $err"
            }
            return
        }
        if {$name eq ""} {
            set ext [string tolower [file extension $held]]
            if {$ext ni {.png .webp .gif .jpg .jpeg .avif}} { set ext .png }
            set name sticker$ext
        }
        set path [file join [$client cget -cache-dir] attachments matrix-out $ts [file tail $name]]
        if {[catch {
            file mkdir [file dirname $path]
            file copy -force -- $held $path
        } err]} {
            $self FailFile $chat $ts "the file could not be copied: $err"
            return
        }
        dict set att path $path
        if {[dict getdef $att size ""] eq ""} { dict set att size [file size $path] }
        $self FileJob $chat $ts $att $path $etype
    }

    # message forward into an encrypted Matrix chat (since 1.3.0; from any
    # chat but a private one): what was said goes as it is, as Element
    # forwards -- an m.text of the original's words, no quote header, no
    # m.relates_to -- and a file as a media event of its own (its bytes
    # encrypted and uploaded anew, the original's words its caption).
    # HEADER, message.tcl's forward header (who wrote it, when, its ids),
    # stays on our row alone: nothing of it goes on the wire. TEXT is the
    # original's body, SHARE its share ({} for none).
    method Forward {chat header text share} {
        if {[dict size $share]} {
            set url [dict get $share url]
            set text [string trim [string map [list $url ""] $text]]
            regsub -all -nocase {(?:aes(?:gcm|cbc)|mxc)://[^\s<>"']+#[0-9a-f]{64,}} $text "" text
            set text [string trim $text]
        }
        set row [$self OwnRow $chat $text ""]
        set ts [dict get $row timestamp]
        dict set row forward $header
        if {![dict size $share]} {
            $client message messagestore store [list [dict remove $row reply_evid]]
            $client message HandleInsertion $chat [list $ts] 1
            $self Enqueue $chat [dict create kind message oid $ts body $text reply ""]
            return $ts
        }
        set path [dict getdef $share path ""]
        set att [dict replace $share url ""]
        dict set row server_status uploading
        dict set row attachments [list $att]
        $client message messagestore store [list [dict remove $row reply_evid]]
        $client message HandleInsertion $chat [list $ts] 1
        $self Enqueue $chat [dict create kind file oid $ts content "" reply ""]
        if {$path ne "" && [file isfile $path]} {
            $self FileJob $chat $ts $att $path
        } else {
            set name [dict getdef $share name ""]
            if {$name eq ""} { set name [file tail [lindex [split $url #?] 0]] }
            if {$name eq ""} { set name file }
            $self Fetched $chat $ts $att $url $name m.room.message
        }
        return $ts
    }

    # message retry_upload on a failed file of ours: the same row uploading
    # again from its local copy (nothing is deleted).
    method RetryUpload {chat ts} {
        set row [$client message messagestore rowAt $chat $ts]
        if {$row eq "" || [dict get $row server_status] ne "failed"} return
        set att [lindex [dict getdef $row attachments {}] 0]
        set path [dict getdef $att path ""]
        if {$path eq "" || ![file isfile $path]} {
            error "retry_upload: the file is no longer here"
        }
        $client message messagestore markUploading $chat [dict get $row own_id]
        $client emit message <Status> -jid $chat -timestamp $ts -server_status uploading -fail_reason ""
        set etype [expr {[dict getdef $row sticker 0] ? "m.sticker" : "m.room.message"}]
        $self Enqueue $chat [dict create kind file oid $ts content "" etype $etype]
        $self FileJob $chat $ts $att $path $etype
    }

    # A file job's upload failed: the row is failed (FailUpload), the job
    # leaves the queue.
    method FailFile {chat ts why} {
        $client message FailUpload $chat $ts $ts $why
        foreach job [dict getdef $SendQ $chat {}] {
            if {[dict get $job oid] eq $ts} {
                $self Done $chat $job
                break
            }
        }
    }

    # The job's content is here: filled in where it waits, and the queue
    # goes on when it was waiting at the head.
    method FillFile {chat ts content} {
        set q [dict getdef $SendQ $chat {}]
        set i -1
        foreach job $q { incr i; if {[dict get $job oid] eq $ts} break }
        if {$i < 0 || $i >= [llength $q] || [dict get [lindex $q $i] oid] ne $ts} return
        set job [lindex $q $i]
        dict set job content $content
        dict set SendQ $chat [lreplace $q $i $i $job]
        if {$i == 0} { dict set SendBusy $chat 0 }
        $self Pump $chat
    }

    # The file at PATH encrypted and, with the thumbnail ATT carries when it
    # is small enough, uploaded: the thumbnail first.
    method FileJob {chat ts att path {etype m.room.message}} {
        if {[catch {$self EncryptToTemp $path} enc]} {
            $self FailFile $chat $ts "encrypt: $enc"
            return
        }
        lassign $enc tmp fileObj
        set job [dict create ts $ts att $att path $path tmp $tmp file $fileObj thumb "" thumb_url "" \
            etype $etype]
        lassign [thumb_data_parts [dict getdef $att thumb ""]] tMime tData
        if {$tData ne "" && ![catch {binary decode base64 $tData} tBytes] && [string length $tBytes] > 0
                && [string length $tBytes] <= $::tacky::xmpp::client::matrix::THUMB_MAX
                && ![catch {$self EncryptToTemp "" $tBytes} tenc]} {
            lassign $tenc ttmp tObj
            dict set job thumb [dict create tmp $ttmp file $tObj mime $tMime \
                w [dict getdef $att thumb_width 0] h [dict getdef $att thumb_height 0] \
                size [string length $tBytes]]
            set tok [$self Hold $job]
            $client file UploadSealed -id ${ts}t -path $ttmp -encrypt 0 \
                -command [mymethod Via OnThumbUp $chat $tok] -onerror [mymethod Via OnThumbUp $chat $tok ""]
            return
        }
        $self UploadMain $chat $job
    }

    # The thumbnail's upload over, well or not: the file goes without one
    # when it failed.
    method OnThumbUp {chat job url {why ""}} {
        file delete -- [dict get $job thumb tmp]
        if {$url eq ""} {
            jlog inform "matrix: a thumbnail was not uploaded ($why); the file goes without one"
            dict set job thumb ""
        } else {
            dict set job thumb_url $url
        }
        $self UploadMain $chat $job
    }

    method UploadMain {chat job} {
        set tok [$self Hold $job]
        $client file UploadSealed -id [dict get $job ts] -path [dict get $job tmp] -encrypt 0 \
            -command [mymethod Via OnFileUp $chat $tok] -onerror [mymethod Via OnFileUpError $chat $tok]
    }

    method OnFileUpError {chat job why} {
        file delete -- [dict get $job tmp]
        $self FailFile $chat [dict get $job ts] $why
    }

    # The ciphertext is up: the gateway names it, and the thumbnail's.
    method OnFileUp {chat job url} {
        file delete -- [dict get $job tmp]
        set ts [dict get $job ts]
        if {$url eq ""} {
            $self FailFile $chat $ts "upload failed"
            return
        }
        set asks [list [list main $url]]
        if {[dict get $job thumb_url] ne ""} { lappend asks [list thumb [dict get $job thumb_url]] }
        if {![$self IsMatrix $chat]} {
            # Between XMPP accounts no gateway mints an mxc: the
            # EncryptedFile names the ciphertext's https url on our own
            # upload service (megolm-0 §6).
            set got [dict create]
            foreach a $asks { dict set got [lindex $a 0] [lindex $a 1] }
            $self QueueFile $chat $job $got
            return
        }
        $self MediaIds $chat $job $asks {}
    }

    # <media-id/> for each uploaded url in turn, then the job is queued.
    method MediaIds {chat job asks got} {
        if {![llength $asks]} {
            $self QueueFile $chat $job $got
            return
        }
        lassign [lindex $asks 0] which url
        $self Iq get [$self OwnGateway] [j media-id -ns $::tacky::xmpp::client::matrix::NS -url $url \
            -mime application/octet-stream] \
            [mymethod Via OnMediaId $chat [$self Hold $job] [lrange $asks 1 end] $got $which]
    }

    method OnMediaId {chat job asks got which verdict answer} {
        set ts [dict get $job ts]
        if {$verdict ne "ok"} {
            $self FailFile $chat $ts "the gateway gave the file no address: [ErrorText $answer]"
            return
        }
        set mxc [xsearch $answer media-id -get @mxc]
        if {[::tacky::xmpp::matrix::media_parse $mxc] eq ""} {
            $self FailFile $chat $ts "the gateway answered no mxc address"
            return
        }
        dict set got $which $mxc
        $self MediaIds $chat $job $asks $got
    }

    # The event's content made, the row uploaded (pending, its attachment
    # named by the mxc with its key), and the job queued behind the chat's.
    method QueueFile {chat job got} {
        set ts [dict get $job ts]
        set att [dict get $job att]
        set fileObj [::tacky::xmpp::matrix::jput [dict get $job file] url \
            [::tacky::xmpp::matrix::jstr [dict get $got main]]]
        set thumb ""
        set rowAtt [dict replace $att url [::tacky::xmpp::matrix::media_url [dict get $got main] $fileObj]]
        if {[dict exists $got thumb]} {
            set t [dict get $job thumb]
            set tObj [::tacky::xmpp::matrix::jput [dict get $t file] url \
                [::tacky::xmpp::matrix::jstr [dict get $got thumb]]]
            set thumb [dict create src $tObj w [dict get $t w] h [dict get $t h] \
                mime [dict get $t mime] size [dict get $t size]]
            dict set rowAtt thumb_url [::tacky::xmpp::matrix::media_url [dict get $got thumb] $tObj]
        }
        set row [$client message messagestore rowAt $chat $ts]
        set caption [if {$row ne ""} {string trim [dict get $row body]}]
        if {[dict get $job etype] eq "m.sticker"} {
            set content [$self StickerContent $rowAtt $fileObj]
        } else {
            set content [$self MediaContent $rowAtt $fileObj $thumb $caption]
        }
        # The row's body stays its caption, a sticker's its name
        # (markUploaded's body argument).
        $client message messagestore markUploaded $chat $ts $caption "" [list $rowAtt] matrix
        $client message EmitMessagePatch $chat $ts
        $client emit message <Status> -jid $chat -timestamp $ts -server_status pending
        $self FillFile $chat $ts $content
    }

    # The m.image/m.file/m.audio/m.video content of a row's attachment ATT
    # with its EncryptedFile SRC and THUMB ({src w h mime size} or "").
    # An m.sticker's content: the sticker's name, its picture SRC.
    method StickerContent {att src} {
        ::tacky::xmpp::matrix::sticker_content [dict getdef $att desc [dict getdef $att name ""]] \
            [dict getdef $att mime ""] [dict getdef $att size ""] [dict getdef $att width 0] \
            [dict getdef $att height 0] $src
    }

    method MediaContent {att src thumb {caption ""}} {
        ::tacky::xmpp::matrix::media_content [dict getdef $att type file] [dict get $att name] \
            [dict getdef $att mime ""] [dict getdef $att size ""] [dict getdef $att width 0] \
            [dict getdef $att height 0] [dict getdef $att duration 0] $src $thumb $caption
    }

    # A row's content again, from its attachment (a resend after a
    # reconnect: the key, iv and hash are the url's fragment; the
    # thumbnail's its thumb_url), "" when the attachment names no mxc.
    method ContentOfRow {row} {
        set att [lindex [dict getdef $row attachments {}] 0]
        if {$att eq ""} { return "" }
        set p [::tacky::xmpp::matrix::media_parse [dict getdef $att url ""]]
        if {$p eq "" || [dict get $p key] eq ""} { return "" }
        set src [::tacky::xmpp::matrix::encrypted_file [dict get $p mxc] [dict get $p key] \
            [dict get $p iv] [dict get $p sha256]]
        set thumb ""
        set tp [::tacky::xmpp::matrix::media_parse [dict getdef $att thumb_url ""]]
        if {$tp ne "" && [dict get $tp key] ne ""} {
            lassign [thumb_data_parts [dict getdef $att thumb ""]] tMime tData
            set thumb [dict create src [::tacky::xmpp::matrix::encrypted_file [dict get $tp mxc] \
                    [dict get $tp key] [dict get $tp iv] [dict get $tp sha256]] \
                w [dict getdef $att thumb_width 0] h [dict getdef $att thumb_height 0] \
                mime [if {$tMime ne ""} {string cat $tMime} else {string cat image/jpeg}] \
                size [expr {$tData ne "" ? [string length [binary decode base64 $tData]] : 0}]]
        }
        if {[dict getdef $row sticker 0]} { return [$self StickerContent $att $src] }
        $self MediaContent $att $src $thumb [string trim [dict get $row body]]
    }

    # {tmp fileObject}: the bytes (PATH's, or BYTES) encrypted whole under a
    # fresh key to a temporary file in the cache, the EncryptedFile object
    # without its url.
    method EncryptToTemp {path {bytes ""}} {
        if {$path ne ""} {
            set fh [open $path rb]
            try { set bytes [read $fh] } finally { close $fh }
        }
        set enc [::tacky::xmpp::matrix::encrypt_file $bytes]
        set tmp [file join [$client cget -cache-dir] attachments upload \
            "[tacky::clock microseconds][incr TmpSeq].mxc"]
        file mkdir [file dirname $tmp]
        set out [open $tmp wb]
        try { puts -nonewline $out [dict get $enc ciphertext] } finally { close $out }
        set fileObj [dict get $enc file]
        unset -nocomplain bytes enc
        return [list $tmp $fileObj]
    }
    variable TmpSeq 0

    # file.tcl's download of an mxc:// url: the gateway asked for the
    # re-hosted copy's url (<media-fetch/>: the ciphertext's for an
    # encrypted file, fetched as any download under the user's gates). CMD
    # hears {ok {url U key K iv I sha256 S size N}} (key, iv and sha256 ""
    # for a plain mxc) or {error TEXT}.
    method FetchFile {url cmd} {
        set p [::tacky::xmpp::matrix::media_parse $url]
        if {$p eq ""} {
            {*}$cmd error "not a Matrix media url"
            return
        }
        if {[string match https://* [dict get $p mxc]]} {
            # megolm/0's own form: the ciphertext is where the url says.
            {*}$cmd ok [dict create url [dict get $p mxc] key [dict get $p key] iv [dict get $p iv] \
                sha256 [dict get $p sha256] size 0]
            return
        }
        if {![$self Enabled] || [$self OwnGateway] eq ""} {
            {*}$cmd error "no Matrix gateway serves this account"
            return
        }
        $self Iq get [$self OwnGateway] [j media-fetch -ns $::tacky::xmpp::client::matrix::NS \
            -mxc [dict get $p mxc]] [mymethod ViaFirst OnMediaFetched [$self Hold $p] $cmd]
    }

    method OnMediaFetched {p cmd verdict answer} {
        if {$verdict ne "ok"} {
            {*}$cmd error "the gateway could not fetch the file: [ErrorText $answer]"
            return
        }
        set u [xsearch $answer media-fetch -get @url]
        if {![string match -nocase https://* $u] && ![string match -nocase http://* $u]} {
            {*}$cmd error "the gateway answered no http(s) url"
            return
        }
        set size [xsearch $answer media-fetch -get @size]
        {*}$cmd ok [dict create url $u key [dict get $p key] iv [dict get $p iv] \
            sha256 [dict get $p sha256] size [expr {[string is entier -strict $size] ? $size : 0}]]
    }

    # The downloaded ciphertext at PART checked against its hash and
    # decrypted: the plaintext (file.tcl keeps it as the at-rest mode says,
    # KeepMtproto, and deletes PART).
    method OpenFile {part key iv sha256} {
        set fh [open $part rb]
        try { set ct [read $fh] } finally { close $fh }
        return [::tacky::xmpp::matrix::decrypt_file \
            [::tacky::xmpp::matrix::encrypted_file "" $key $iv $sha256] $ct]
    }

    # The XEP-0447 share of a media event (media_of's dict): the XEP-0446
    # metadata and one <url-data/> source, the mxc with its key when
    # encrypted, which message.tcl ingests as any share's attachment. The
    # event's thumbnail (thumbnail_file, or a plain thumbnail_url) rides as
    # a XEP-0264 <thumbnail/> whose uri is its Matrix url, with
    # thumbnail_info's type, size and dimensions: message.tcl takes such a
    # uri only from a node this module made (matrix_decrypted, matrix_media)
    # and has the library fetch it (FetchThumb) rather than the host.
    proc MediaShare {m} {
        set fileKids {}
        if {[dict getdef $m thumb_url ""] ne ""} {
            set ta [dict create uri [dict get $m thumb_url]]
            if {[dict getdef $m thumb_mime ""] ne ""} { dict set ta media-type [dict get $m thumb_mime] }
            foreach {k a} {thumb_width width thumb_height height thumb_size size} {
                set v [dict getdef $m $k ""]
                if {[string is entier -strict $v] && $v > 0} { dict set ta $a $v }
            }
            lappend fileKids [Node thumbnail $ta {} "" urn:xmpp:thumbs:1]
        }
        if {[dict get $m mime] ne ""} { lappend fileKids [Node media-type {} {} [dict get $m mime]] }
        if {[dict get $m name] ne ""} { lappend fileKids [Node name {} {} [dict get $m name]] }
        foreach k {width height} {
            set v [dict get $m $k]
            if {[string is entier -strict $v] && $v > 0} { lappend fileKids [Node $k {} {} $v] }
        }
        set size [dict get $m size]
        if {[string is entier -strict $size] && $size > 0} { lappend fileKids [Node size {} {} $size] }
        set d [dict get $m duration]
        if {[string is entier -strict $d] && $d > 0} { lappend fileKids [Node length {} {} $d] }
        set src [Node sources {} [list [Node url-data [dict create target [dict get $m url]] {} "" \
            http://jabber.org/protocol/url-data]] "" urn:xmpp:sfs:0]
        set disp [expr {[dict get $m kind] eq "image" ? "inline" : "attachment"}]
        Node file-sharing [dict create disposition $disp] \
            [list [Node file {} $fileKids "" urn:xmpp:file:metadata:0] $src] "" urn:xmpp:sfs:0
    }

    # A media event that came in the clear (its `file` or `url` inside a
    # plain m.room.message the gateway forwarded as JSON): the share's
    # message for message.tcl, the body the url as any share's.
    method MediaNode {stanza f chat m} {
        set kids [Kept $stanza]
        lappend kids [MediaShare $m]
        lappend kids [Node body {} {} [if {[dict get $m caption] ne ""} {dict get $m caption} else {dict get $m url}]]
        if {[dict get $f id] ne ""} {
            lappend kids [Node origin-id [dict create id [dict get $f id]] {} "" urn:xmpp:sid:0]
        }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        # Made here, never read off the wire: what lets message.tcl take
        # the share's Matrix thumbnail (MergeThumbnail).
        dict set n matrix_media 1
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # The thumbnail of a received media event (MediaShare's <thumbnail/>,
    # message.tcl FetchThumbnails): fetched by the library itself as an
    # automatic download of the chat's sender FROM (OCC its occupant id in
    # a room), so exactly the automatic-download rule of the chat's files
    # applies (file.tcl download -auto: the policy, the host rule, a gateway
    # fetch only for a Matrix chat's sender), the size that counts the
    # thumbnail's own, at most THUMB_FETCH_MAX:
    # thumbnail_info's size first, then the bytes received. The file is
    # checked against its hash and decrypted as any (OpenFile); its bytes
    # must be a PNG, JPEG or WebP picture by their own signature. It goes
    # on the row TARGETID of AUTHOR in CHAT, attachment IDX, as a data: URI
    # with INFO's width and height, once: a row with a thumbnail already (an
    # archive replay) is left alone. Anything else leaves no thumbnail and a
    # debug line; nothing reaches the user.
    method FetchThumb {chat from occ targetId author idx url info} {
        set max $::tacky::xmpp::client::matrix::THUMB_FETCH_MAX
        set size [dict getdef $info size ""]
        if {[string is entier -strict $size] && $size > $max} {
            jlog debug "matrix: a received thumbnail of $size bytes is over $max: not fetched"
            return
        }
        if {[$self RowThumbed $chat $targetId $author $idx]} return
        if {[catch {$client file DownloadCapped $max -url $url -auto 1 -from $from -occupant_id $occ \
                -command [mymethod OnThumbFetched $chat $targetId $author $idx $url $info] \
                -onerror [mymethod OnThumbRefused $url]} err]} {
            jlog debug "matrix: a received thumbnail was not fetched: $err"
        }
    }

    # ATTS with the Matrix thumbnails MergeThumbnail kept (thumb_mxc) taken
    # off -- their urls and keys never reach a row -- and each one's fetch
    # started once the row is stored (FetchThumb), for the row TARGETID of
    # AUTHOR that FROM sent (OCC its occupant id in a room); the first of
    # ATTS is the row's attachment BASE.
    method TakeThumbs {chat atts from occ targetId author {base 0}} {
        set out {}
        set idx $base
        foreach att $atts {
            if {[dict exists $att thumb_mxc]} {
                set url [dict get $att thumb_mxc]
                set info [dict get $att thumb_mxc_info]
                dict unset att thumb_mxc
                dict unset att thumb_mxc_info
                if {$targetId ne ""} {
                    tacky::clock after 0 [mymethod FetchThumb $chat $from $occ $targetId $author $idx $url $info]
                }
            }
            lappend out $att
            incr idx
        }
        return $out
    }

    # 1 when CHAT's row TARGETID of AUTHOR has a thumbnail on attachment IDX
    # already, or is not that author's.
    method RowThumbed {chat targetId author idx} {
        set row [$client message messagestore rowByTarget $chat $targetId]
        if {$row eq ""} { return 0 }
        if {[dict get $row from_jid] ne $author} { return 1 }
        set att [lindex [dict getdef $row attachments {}] $idx]
        expr {$att eq "" || [dict getdef $att thumb ""] ne ""}
    }

    method OnThumbRefused {url why} {
        jlog debug "matrix: a received thumbnail was not fetched: $why"
    }

    method OnThumbFetched {chat targetId author idx url info args} {
        # An automatic download the rule held back ends with nothing held.
        if {[catch {$client file read -url $url} bytes] || $bytes eq ""} {
            jlog debug "matrix: a received thumbnail was not fetched (held back or gone)"
            return
        }
        set max $::tacky::xmpp::client::matrix::THUMB_FETCH_MAX
        if {[string length $bytes] > $max} {
            jlog debug "matrix: a received thumbnail of [string length $bytes] bytes is over $max: dropped"
            return
        }
        set mime [ThumbSniff $bytes]
        if {$mime eq ""} {
            jlog debug "matrix: a received thumbnail is no PNG, JPEG or WebP picture: dropped"
            return
        }
        set data [thumb_data_uri $mime [binary encode base64 $bytes] $max]
        if {$data eq ""} return
        set row [$client message messagestore rowByTarget $chat $targetId]
        if {$row eq "" || [dict get $row from_jid] ne $author} return
        set atts [dict get $row attachments]
        if {$idx >= [llength $atts]} return
        set att [lindex $atts $idx]
        if {[dict getdef $att thumb ""] ne ""} return
        dict set att thumb $data
        foreach {k a} {width thumb_width height thumb_height} {
            set v [dict getdef $info $k ""]
            if {[string is entier -strict $v] && $v > 0} { dict set att $a $v }
        }
        $client message messagestore setP2pRow $chat [dict get $row timestamp] \
            -attachments [lreplace $atts $idx $idx $att]
        $client message EmitMessagePatch $chat [dict get $row timestamp]
    }

    # The type a picture's own bytes say: PNG, JPEG or WebP, "" for
    # anything else (the event's mimetype is never taken on its word).
    proc ThumbSniff {bytes} {
        if {[string range $bytes 0 7] eq "\x89PNG\r\n\x1a\n"} { return image/png }
        if {[string range $bytes 0 2] eq "\xff\xd8\xff"} { return image/jpeg }
        if {[string range $bytes 0 3] eq "RIFF" && [string range $bytes 8 11] eq "WEBP"} { return image/webp }
        return ""
    }

    # =====================================================================
    # The send queue: one job at a time per chat
    # =====================================================================

    method Enqueue {chat job} {
        # A correction, a reaction or a retraction has no row that says it is
        # still to go, as a line has: it is kept until it went (Done).
        if {[dict get $job kind] eq "edit" || [dict getdef $job type ""] in {m.reaction m.room.redaction}} {
            $self Put job/[dict get $job oid] [dict create chat $chat job $job]
        }
        dict lappend SendQ $chat $job
        $self Pump $chat
    }

    # The kept jobs of a process that ended before they went, of CHAT ("" for
    # every chat), in the order they were made, each behind the line of ours
    # it is about: a chat's wait where that line is still to be sent again
    # (Resend, once the archive has been asked for it).
    method KeptGo {{chat ""}} {
        set held [dict create]
        foreach k [lsort -command [myproc ByMade] [$self Keys job/*]] {
            set e [$self Get $k]
            set c [dict get $e chat]
            set job [dict get $e job]
            if {($chat ne "" && $c ne $chat) || [dict exists $held $c]} continue
            set q [dict getdef $SendQ $c {}]
            if {[lsearch -exact [lmap j $q { dict get $j oid }] [dict get $job oid]] >= 0} continue
            set row [$self JobTarget $c $job]
            # What it was to change is not here any more (deleted, the chat
            # cleared or removed): it goes no more. A retraction does.
            if {$row eq "" && ([dict get $job kind] eq "edit" || [dict getdef $job react ""] ne "")} {
                $self Del $k
                continue
            }
            if {$row ne "" && [dict get $row own_id] ne "" && [dict get $row server_status] in {pending uploading}
                    && [lsearch -exact [lmap j $q { dict get $j oid }] [dict get $row own_id]] < 0} {
                dict set held $c 1
                continue
            }
            dict lappend SendQ $c $job
        }
    }
    proc ByMade {a b} {
        set n {k { regexp {([0-9]+)(?:\.([0-9]+))?$} $k -> t i; list $t [expr {$i eq "" ? 0 : $i}] }}
        lassign [apply $n $a] at ai
        lassign [apply $n $b] bt bi
        expr {$at != $bt ? ($at < $bt ? -1 : 1) : $ai - $bi}
    }
    # The row a kept job is about, "" when it is not here.
    method JobTarget {chat job} {
        set ms [list $client message messagestore]
        if {[dict get $job kind] eq "edit"} { return [{*}$ms rowByOwnId $chat [dict get $job target_oid]] }
        if {[dict getdef $job retracts ""] ne ""} { return [{*}$ms rowAt $chat [dict get $job retracts]] }
        if {[dict getdef $job react ""] ne ""} { return [{*}$ms rowByTarget $chat [lindex [dict get $job react] 0]] }
        return ""
    }

    method Pump {chat} {
        if {[dict getdef $SendBusy $chat 0] || !$Live} return
        set q [dict getdef $SendQ $chat {}]
        if {![llength $q]} return
        dict set SendBusy $chat 1
        $self Plan $chat [lindex $q 0]
    }

    # The job done (or failed): the next.
    method Done {chat job {why ""}} {
        set q [dict getdef $SendQ $chat {}]
        set i [lsearch -exact $q $job]
        if {$i >= 0} { dict set SendQ $chat [lreplace $q $i $i] }
        if {[$self Has job/[dict get $job oid]]} { $self Del job/[dict get $job oid] }
        # (A reaction that did not go needs no taking back.)
        if {$why ne "" && [dict getdef $job react ""] ne ""} { dict unset Unwanted [dict get $job react] }
        if {$why ne ""} { $self ChangeRefused $chat $job $why }
        # (A file that failed behind the head leaves the head at its work.)
        if {$i == 0} { dict set SendBusy $chat 0 }
        if {$why ne "" && [dict get $job kind] in {message file location}} {
            jlog inform "matrix: a message to $chat failed: $why"
            $client message MarkOutgoingFailed $chat [dict get $job oid] matrix 0 $why
        }
        if {[dict getdef $job retracts ""] ne ""} {
            if {$why eq ""} {
                $self OnRedacted $chat [dict get $job retracts] ok ""
            } else {
                $self RetractRefused $chat [dict get $job retracts] $why
            }
        }
        # A verification's event that did not go: the verification ends
        # here (a cancel that did not go ends nothing more).
        if {$why ne "" && [dict get $job kind] eq "event" && [dict getdef $job sas ""] ne ""
                && [dict getdef $job type ""] ne "m.key.verification.cancel"} {
            $self SasUnsent [dict get $job sas] $why
        }
        $self Later Pump $chat
    }

    method Plan {chat job} {
        # A file still being encrypted and uploaded: the queue waits for it.
        if {[dict get $job kind] eq "file" && [dict get $job content] eq ""} return
        if {![$self IsMatrix $chat] && ![$self IsMegolm $chat] && [$self SealedElsewhere $chat]} {
            $self Done $chat $job [if {[$self AtFormerGateway $chat]} {
                string cat "this chat was at the account's former Matrix gateway; it goes on at [$self A gw]"
            } else {
                string cat "this encrypted chat went through a gateway that is not the account's; not sent in the clear"
            }]
            return
        }
        set room [dict getdef $JidRoom [Bare $chat] ""]
        # The room's members are asked again when the last <room-info/>
        # answer is five minutes old, or a MUC presence of the room came
        # since (OnRoomPresence); a send of ours renews nothing (AUDIT-B B5:
        # a room written to every five minutes was never asked again).
        if {$room ne "" && [tacky::clock milliseconds] - [dict getdef $Fresh $room 0] < 300000} {
            $self PlanRoom $chat $job ok $room
            return
        }
        $self RoomInfo $chat [mymethod Via PlanRoom $chat [$self Hold $job]]
    }

    variable Fresh {}
    # chat -> {since MS job JOB timer ID}: a send parked for its room's facts
    # (NativeWait)
    variable NativeWaits {}

    method PlanRoom {chat job verdict {room ""}} {
        switch -- $verdict {
            missing {
                if {![$self IsMatrix $chat]} {
                    $self Done $chat $job "the chat is no Megolm room"
                    return
                }
                if {[string match {*\?join} $chat] || [RoomShaped [Bare $chat]] || ![$self EncryptDms]} {
                    $self Plain $chat $job
                    return
                }
                # A new DM: created encrypted.
                $self SetEncryption $chat [mymethod Via PlanCreated $chat [$self Hold $job]]
                return
            }
            error {
                if {$room in {no_members unknown_room} && ![$self IsMatrix $chat]} {
                    # Its members are the join's to tell: a row waits for that
                    # with the message module, as any line to the room does.
                    if {[dict get $job kind] in {message file location}
                            && [$client message MegolmWaits $chat [dict get $job oid] 1]} {
                        $self Done $chat $job
                        return
                    }
                    if {[$self NativeWait $chat $job $room]} return
                }
                $self Done $chat $job "the room: $room"
                return
            }
        }
        if {![dict getdef [$self Get room/$room] encrypted 0]} {
            $self Plain $chat $job
            return
        }
        $self PlanDevices $chat $job $room
    }

    method PlanCreated {chat job verdict {room ""}} {
        if {$verdict ne "ok"} {
            $self Done $chat $job "the DM could not be created encrypted ($room)"
            return
        }
        $self EmitState [Bare $chat]
        $self PlanDevices $chat $job $room
    }

    # An unencrypted room: the message goes as the gateway's plain mapping
    # (an existing unencrypted chat stays as it is).
    method Plain {chat job} {
        lassign [$self Addressing $chat] etype to
        set oid [dict get $job oid]
        # Nothing of this module's goes in the clear between XMPP accounts:
        # a chat that is no Megolm room is message.tcl's to send.
        if {![$self IsMatrix $chat]} {
            $self Done $chat $job "the chat is not Megolm-encrypted"
            return
        }
        # A chat this device knew encrypted never goes in the clear on the
        # gateway's word (a room-info item-not-found, or a room id of no
        # encryption): the job fails and nothing is written.
        if {[$self ChatWasEncrypted $chat]} {
            $self Done $chat $job "the gateway names this encrypted chat's room unencrypted or unknown; not sent in the clear"
            return
        }
        if {[dict get $job kind] eq "event"} {
            # A verification event in an unencrypted DM goes as it is.
            dict set Outstanding $oid [list $chat event [dict getdef $job sas ""]]
            $client write [j message -to $to -type $etype -id $oid {
                j event -ns $::tacky::xmpp::client::matrix::NS -type [dict get $job type] \
                    -body [::tacky::xmpp::matrix::jtext [dict get $job content]]
                j store -ns urn:xmpp:hints
            }]
            $self Done $chat $job
            return
        }
        if {[dict get $job kind] eq "file"} {
            # Encrypted for a room that turned out unencrypted (its room
            # first heard of here): never in the clear; the user sends it
            # again, which now goes the plain way (Routes).
            $self Done $chat $job "the chat is not end-to-end encrypted; send the file again"
            return
        }
        # A location in a room that turned out unencrypted goes as its body,
        # the geo: URI the gateway maps.
        if {[dict get $job kind] ni {message location}} {
            $self Done $chat $job
            return
        }
        $client write [j message -to $to -type $etype -id $oid {
            j body -body [dict get $job body]
            j origin-id -ns urn:xmpp:sid:0 -id $oid
        }]
        set row [$client message messagestore rowByOwnId $chat $oid]
        if {$row ne ""} {
            $client message messagestore setEncryption $chat [dict get $row timestamp] ""
            $client emit message <Status> -jid $chat -timestamp [dict get $row timestamp] \
                -server_status pending -fail_reason "" -encryption ""
        }
        $self Done $chat $job
    }

    # 1 when a room row of CHAT was ever encrypted (a room's encryption
    # never goes off: TakeRoomInfo and Open keep it), or lines of it say so.
    method ChatWasEncrypted {chat} {
        set b [Bare $chat]
        foreach k [$self Keys room/*] {
            set r [$self Get $k]
            if {[dict getdef $r jid ""] eq $b && [$self RoomSealed [string range $k 5 end] $b]} { return 1 }
        }
        # No row of it yet: known by its lines alone.
        if {[dict exists $JidRoom $b] && [$self Has room/[dict get $JidRoom $b]]} { return 0 }
        # (`unknown` counts as sealed.)
        return [expr {[$self LinesSealed $b] ne "0"}]
    }

    proc Members {r} {
        set out {}
        dict for {m st} [dict getdef $r members {}] {
            if {$st in {join invite}} { lappend out $m }
        }
        return $out
    }

    method PlanDevices {chat job room} {
        set r [$self Get room/$room]
        set members [Members $r]
        set me [$self OwnMxid]
        if {$me ni $members} { lappend members $me }
        set stale {}
        set now [tacky::clock milliseconds]
        foreach m $members {
            set u [$self Get user/$m]
            if {$u eq "" || $now - [dict getdef $u fetched_at 0] > $::tacky::xmpp::client::matrix::QUERY_MAX_AGE_MS} {
                lappend stale $m
            }
        }
        if {[llength $stale]} {
            $self Query $stale [mymethod Via PlanSession $chat [$self Hold $job] $room]
            return
        }
        $self PlanSession $chat $job $room 1
    }

    # Our outbound session for the room, rotated when due (age, count, a
    # member or a device gone).
    # STRICT: member -> UserVerified, where the caller has asked already.
    method Outbound {room {strict {}}} {
        set r [$self Get room/$room]
        set o [$self Get megolm_out/$room]
        set now [tacky::clock milliseconds]
        set pms [dict getdef $r rotation_period_ms ""]
        set pmsg [dict getdef $r rotation_period_msgs ""]
        if {![string is wide -strict $pms] || $pms <= 0} { set pms $::tacky::xmpp::client::matrix::ROTATION_MS }
        if {![string is wide -strict $pmsg] || $pmsg <= 0} { set pmsg $::tacky::xmpp::client::matrix::ROTATION_MSGS }
        set why ""
        if {$o ne ""} {
            set why [::tacky::xmpp::matrix::needs_rotation $o $now $pms $pmsg]
            # A device we shared with is gone, or is one its user's devices
            # the user verified leave out now (PlanSession would withhold it).
            if {$why eq ""} {
                dict for {rcpt how} [dict getdef $o shared {}] {
                    set d [$self Get device/$rcpt]
                    if {$d eq ""} { set why devices; break }
                    if {$how ne "1" || [dict get $d trust] eq "verified"} continue
                    set m [string range $rcpt 0 [string last / $rcpt]-1]
                    if {![dict exists $strict $m]} { dict set strict $m [$self UserVerified $m] }
                    if {[dict get $strict $m]} { set why unverified; break }
                }
            }
        }
        if {$o ne "" && $why eq ""} { return $o }
        if {$why ne ""} { jlog debug "matrix: the session of $room rotates ($why)" }
        set g [::tacky::olm group new]
        set sid [::tacky::olm group id $g]
        set key [::tacky::olm group session_key $g]
        set o [dict create pickle [binary encode base64 [::tacky::olm group to_bytes $g]] sid $sid \
            created $now count 0 members_changed 0 shared {}]
        ::tacky::olm group free $g
        # Our own copy to read our sends back (the room's echo, the archive).
        set h [::tacky::olm inbound new $key]
        set id [::tacky::olm account identity $Acc]
        set in [dict create pickle [binary encode base64 [::tacky::olm inbound to_bytes $h]] \
            sender_key [dict get $id curve25519] ed25519 [dict get $id ed25519] \
            mxid [$self OwnMxid] device [$self OwnDevice] forwarded 0 \
            first_index [::tacky::olm inbound first_index $h] seen {}]
        ::tacky::olm inbound free $h
        $store commit [list [$self PutOp megolm_out/$room $o] [$self PutOp megolm_in/$room/$sid $in]]
        $Backup Noted $room $sid
        return $o
    }

    method PlanSession {chat job room ok} {
        set r [$self Get room/$room]
        set members [Members $r]
        set me [$self OwnMxid]
        if {$me ni $members} { lappend members $me }
        # Each member's devices listed once for the whole of it.
        set listed [dict create]
        set strictOf [dict create]
        foreach m $members {
            dict set listed $m [$self DevicesOf $m]
            dict set strictOf $m [$self UserVerified $m [dict get $listed $m]]
        }
        set o [$self Outbound $room $strictOf]
        set shared [dict getdef $o shared {}]
        set targets {}
        set blocked {}
        set unverified {}
        set held [dict create]
        set ours [$self OwnDevice]
        foreach m $members {
            set any 0
            # Once the user verified this member, their devices not verified
            # get no key (OMEMO's rule, omemo Usable): a new device the
            # member's server adds reads nothing until the user decides.
            set strict [dict get $strictOf $m]
            foreach {dev d} [dict get $listed $m] {
                if {$m eq $me && $dev eq $ours} continue
                set any 1
                set was [dict getdef $shared $m/$dev ""]
                if {$was eq "1"} continue
                if {[dict get $d trust] eq "blocked"} {
                    if {$was ne "withheld"} { lappend blocked $m $dev }
                    continue
                }
                if {$strict && [dict get $d trust] ne "verified"} {
                    # Its bound OMEMO device may verify it (megolm-0 §8.3).
                    $self BindingOf $m $dev
                    set d [$self Get device/$m/$dev]
                }
                if {$strict && [dict getdef $d trust ""] ne "verified"} {
                    if {$was ne "unverified"} {
                        lappend unverified $m $dev
                        dict lappend held $m $dev
                    }
                    continue
                }
                lappend targets $m $dev
            }
            if {!$any && $m ne $me} { jlog inform "matrix: $m has no device keys; skipped in $room" }
        }
        set g [::tacky::olm group from_bytes [binary decode base64 [dict get $o pickle]]]
        set content [::tacky::xmpp::matrix::room_key $room [dict get $o sid] [::tacky::olm group session_key $g]]
        ::tacky::olm group free $g
        set id [::tacky::olm account identity $Acc]
        if {[llength $blocked]} {
            set w [::tacky::xmpp::matrix::withheld $room [dict get $o sid] [dict get $id curve25519] m.blacklisted]
            $self ToDevice m.room_key.withheld [lmap {m d} $blocked { list $m $d $w }]
            foreach {m d} $blocked { dict set shared $m/$d withheld }
        }
        if {[llength $unverified]} {
            set w [::tacky::xmpp::matrix::withheld $room [dict get $o sid] [dict get $id curve25519] m.unverified]
            $self ToDevice m.room_key.withheld [lmap {m d} $unverified { list $m $d $w }]
            foreach {m d} $unverified { dict set shared $m/$d unverified }
        }
        dict set o shared $shared
        $self Put megolm_out/$room $o
        dict for {m devs} $held {
            jlog inform "matrix: the room key of $room withheld from [llength $devs] unverified device(s) of $m"
            $client emit matrix <KeyWithheld> -jid [Bare $chat] -mxid $m -devices $devs
        }
        if {![llength $targets]} {
            $self PlanEncrypt $chat $job $room {}
            return
        }
        $self SendOlm $targets m.room_key $content [mymethod Via PlanShared $chat [$self Hold $job] $room $targets $PoolGen [dict get $o sid]]
    }

    # The room key went out: a device is marked as having it only when its
    # iq was taken (FAILED, those refused, get it at the next send); one
    # with no Olm session (UNREACHED) is told m.no_olm.
    # Sharing takes turns of the event loop: what changed meanwhile counts.
    # With the stream GEN gone, the job, still at the head, is planned anew
    # at the next connect; with a member or a device gone or left out since,
    # the session is not the one to write under, and another is shared. What
    # was given out is the key of session SID: another in its place by now
    # has been given to nobody.
    method PlanShared {chat job room targets gen sid unreached {failed {}}} {
        if {$gen != $PoolGen || !$Live} return
        set o [$self Get megolm_out/$room]
        if {[dict getdef $o sid ""] ne $sid} {
            $self PlanSession $chat $job $room 1
            return
        }
        set shared [dict getdef $o shared {}]
        set miss [dict create]
        foreach {m d} [concat $unreached $failed] { dict set miss $m/$d 1 }
        foreach {m d} $targets {
            if {![dict exists $miss $m/$d]} { dict set shared $m/$d 1 }
        }
        dict set o shared $shared
        $self Put megolm_out/$room $o
        if {[llength $unreached]} {
            set id [::tacky::olm account identity $Acc]
            set w [::tacky::xmpp::matrix::withheld $room [dict get $o sid] [dict get $id curve25519] m.no_olm]
            $self ToDevice m.room_key.withheld [lmap {m d} $unreached { list $m $d $w }]
        }
        if {[dict get [$self Outbound $room] sid] ne [dict get $o sid]} {
            $self PlanSession $chat $job $room 1
            return
        }
        $self PlanEncrypt $chat $job $room $unreached
    }

    # The job's event Megolm-encrypted and sent.
    method PlanEncrypt {chat job room unreached} {
        set o [$self Get megolm_out/$room]
        set oid [dict get $job oid]
        # Whom it names: a correction's its own, any other's its row's (a
        # retry's too).
        set mentions [dict getdef $job mentions {}]
        if {[dict get $job kind] in {message file} && ![$self IsMatrix $chat]} {
            set mrow [$client message messagestore rowByOwnId $chat $oid]
            if {$mrow ne ""} { set mentions [dict get $mrow mentions] }
        }
        switch -- [dict get $job kind] {
            message {
                set etype m.room.message
                set c [::tacky::xmpp::matrix::jobj msgtype [::tacky::xmpp::matrix::jstr m.text] \
                    body [::tacky::xmpp::matrix::jstr [dict get $job body]] \
                    net.process-one.xmpp-id [::tacky::xmpp::matrix::jstr $oid]]
                if {[dict getdef $job reply ""] ne ""} {
                    set c [::tacky::xmpp::matrix::jput $c m.relates_to m.in_reply_to event_id \
                        [::tacky::xmpp::matrix::jstr [dict get $job reply]]]
                }
            }
            edit {
                set etype m.room.message
                set nc [::tacky::xmpp::matrix::jobj msgtype [::tacky::xmpp::matrix::jstr m.text] \
                    body [::tacky::xmpp::matrix::jstr [dict get $job body]]]
                set c [::tacky::xmpp::matrix::jobj msgtype [::tacky::xmpp::matrix::jstr m.text] \
                    body [::tacky::xmpp::matrix::jstr "* [dict get $job body]"] \
                    m.new_content $nc \
                    net.process-one.xmpp-id [::tacky::xmpp::matrix::jstr $oid] \
                    org.tacky.replaces_xmpp_id [::tacky::xmpp::matrix::jstr [dict get $job target_oid]]]
                if {[dict get $job target] ne ""} {
                    set c [::tacky::xmpp::matrix::jput $c m.relates_to [::tacky::xmpp::matrix::jobj \
                        rel_type [::tacky::xmpp::matrix::jstr m.replace] \
                        event_id [::tacky::xmpp::matrix::jstr [dict get $job target]]]]
                }
            }
            event {
                set etype [dict get $job type]
                set c [dict get $job content]
            }
            location {
                set etype m.room.message
                set c [::tacky::xmpp::matrix::jput [::tacky::xmpp::matrix::location_content \
                    [dict get $job geo] [dict get $job body] [dict get $job description]] \
                    net.process-one.xmpp-id [::tacky::xmpp::matrix::jstr $oid]]
                if {[dict get $job reply] ne ""} {
                    set c [::tacky::xmpp::matrix::jput $c m.relates_to m.in_reply_to event_id \
                        [::tacky::xmpp::matrix::jstr [dict get $job reply]]]
                }
            }
            file {
                set etype [dict getdef $job etype m.room.message]
                set c [::tacky::xmpp::matrix::jput [dict get $job content] net.process-one.xmpp-id \
                    [::tacky::xmpp::matrix::jstr $oid]]
                if {[dict getdef $job reply ""] ne ""} {
                    set c [::tacky::xmpp::matrix::jput $c m.relates_to m.in_reply_to event_id \
                        [::tacky::xmpp::matrix::jstr [dict get $job reply]]]
                }
            }
        }
        if {![$self IsMatrix $chat]} {
            # megolm-0 §6: whom it names, a correction's in what it puts.
            if {[dict get $job kind] eq "edit"} {
                set c [::tacky::xmpp::matrix::jput $c m.new_content \
                    [$self PutMentions [::tacky::xmpp::matrix::jget $c m.new_content] $chat $mentions]]
            } else {
                set c [$self PutMentions $c $chat $mentions]
            }
            # megolm-0 §6: every event names the stanza it rides on.
            set c [::tacky::xmpp::matrix::jput $c net.process-one.xmpp-id [::tacky::xmpp::matrix::jstr $oid]]
        }
        # A room of XMPP accounts we are out of, and mean to be in: the row
        # waits with the message module, sealed when it goes.
        if {[dict get $job kind] in {message file location} && ![$self IsMatrix $chat]
                && [$client message MegolmWaits $chat $oid]} {
            $self Done $chat $job
            return
        }
        set g [::tacky::olm group from_bytes [binary decode base64 [dict get $o pickle]]]
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::tacky::xmpp::matrix::megolm_wrap $room $etype $c]]]
        dict set o pickle [binary encode base64 [::tacky::olm group to_bytes $g]]
        ::tacky::olm group free $g
        dict incr o count
        $self Put megolm_out/$room $o
        set id [::tacky::olm account identity $Acc]
        set ev [::tacky::xmpp::matrix::megolm_event [dict get $id curve25519] [$self OwnDevice] [dict get $o sid] $ct]
        lassign [$self Addressing $chat] mtype to
        # Through a gateway the event is the gateway protocol's; between
        # XMPP accounts megolm/0's (megolm-0 §6).
        set gw [$self IsMatrix $chat]
        if {$gw} {
            # The relation stands in the clear too, as the spec has it
            # ("m.relates_to" of an encrypted event): Element reads an edit,
            # a reply or a reaction off the event as it was sent, and a
            # homeserver aggregates by it. A reaction's emoji is so seen by
            # the servers, as with Element, which sends reactions in the clear.
            set rel [::tacky::xmpp::matrix::jget $c m.relates_to]
            if {$rel ne ""} { set ev [::tacky::xmpp::matrix::jput $ev m.relates_to $rel] }
        }
        set evNs $::tacky::xmpp::client::matrix::NS
        set stanza [j message -to $to -type $mtype -id $oid {
            j body -body $::tacky::xmpp::client::matrix::FALLBACK_BODY
            j encryption -ns $::tacky::xmpp::client::matrix::NS_EME -namespace $evNs -name Megolm
            j event -ns $evNs -type m.room.encrypted \
                -body [::tacky::xmpp::matrix::jtext $ev]
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            # As under OMEMO (message.tcl BuildMessageStanza). A gateway reads
            # the event itself; a reaction is no content.
            if {!$gw && $mtype eq "groupchat" && [dict get $job kind] in {message edit file location}} {
                j #as-is [content::mention_sign [expr {[dict get $job kind] ne "edit"
                    && ([dict getdef $job reply ""] ne "" || [llength $mentions])}]]
            }
            j store -ns urn:xmpp:hints
        }]
        dict set Outstanding $oid [list $chat [dict get $job kind] [dict getdef $job sas ""] \
            [dict getdef $job react ""]]
        # A row's event on the wire is the session's from here, as any
        # send's (message.tcl MarkWired): a catch-up whose walk ends before
        # the gateway's <sent/> or SM's ack (RetryPending) leaves it alone.
        # Until 1.2.1 it found the row pending and not wired and sent the
        # event again: the peer read it twice.
        if {[dict get $job kind] in {message file location}} {
            $client message MarkWired $oid
            if {[string match {*\?join} $chat]} { $client message RoomCopyOut $chat $oid }
        }
        if {[catch {$client write $stanza} err]} {
            $self Done $chat $job "not written: $err"
            return
        }
        if {[dict get $job kind] in {message file location}} {
            set row [$client message messagestore rowByOwnId $chat $oid]
            if {$row ne ""} {
                $client message messagestore setRawXml $chat $oid [::tacky::core::xml::write $stanza]
            }
        }
        if {!$gw} { $self NativeSent $chat $oid }
        $self Done $chat $job
    }

    # oid -> {chat kind}: our events awaiting the gateway's <sent/>.
    variable Outstanding {}

    # {type to} of a send to CHAT.
    method Addressing {chat} {
        set b [Bare $chat]
        if {[string match {*\?join} $chat]} { return [list groupchat $b] }
        return [list chat $b]
    }

    # The gateway's <sent/>: the row sent, the event id kept.
    method OnSent {stanza} {
        set s [xsearch $stanza sent -ns $::tacky::xmpp::client::matrix::NS -get node]
        set oid [xsearch $s -get @id]
        set evid [xsearch $s -get @event]
        set room [xsearch $s -get @room]
        set o [dict getdef $Outstanding $oid ""]
        dict unset Outstanding $oid
        set chat [lindex $o 0]
        if {$chat eq "" && $room ne ""} {
            set rr [$self Get room/$room]
            if {$rr ne ""} { set chat [dict get $rr jid] }
        }
        if {$oid eq ""} return
        if {$chat eq ""} {
            # Another device's send in a room this device has not heard of
            # yet: what it keeps under the XMPP id is known by the event id
            # all the same, and the row gets its alias when a chat names it.
            if {$o eq ""} { $self OwnEventId "" $oid $evid }
            return
        }
        # A reaction of ours: its event id is what takes it back.
        set react [lindex $o 3]
        if {$react ne ""} {
            if {$evid ne ""} { $self OwnReactionSent $chat {*}$react $evid }
            return
        }
        # An in-room verification request of ours: its event id is the
        # transaction's from now on.
        set sasKey [lindex $o 2]
        if {$sasKey ne "" && $evid ne "" && [dict exists $Sas $sasKey]
                && [dict get $Sas $sasKey s txn] eq ""} {
            dict set Sas $sasKey s txn $evid
        }
        if {$evid ne ""} {
            foreach c [list $chat $chat?join] {
                catch {$client message messagestore addAlias $c $evid $oid}
            }
        }
        # Not ours in flight here: another device of the account sent it
        # (since 1.3.0 the gateway's <sent/> goes to each of the account's
        # devices bound to it, not the sender's alone), or this device
        # before a restart. A reaction or the reactions to our message that
        # this device keeps under the XMPP id its carbon named are known by
        # the event id from now on (OwnEventId).
        if {$o eq ""} { $self OwnEventId [Bare $chat] $oid $evid }
        $client message ConfirmOwnIds [list $oid]
    }

    # The XMPP id of our event EVID another device sent, "" when no <sent/>
    # named it here (EvOf).
    method OidOfEvent {evid} {
        if {[string index $evid 0] ne "\$"} { return "" }
        dict for {oid v} $EvOf {
            if {[lindex $v 1] eq $evid} { return $oid }
        }
        return ""
    }

    # EVID made an alias of our row of XMPP id OID in CHAT, when CHAT holds
    # one (a carbon's row; a <sent/> that came before the room was known
    # left it without): 1 when the row is there.
    method OwnAlias {chat oid evid} {
        if {$chat eq "" || $oid eq "" || [catch {$client message messagestore rowByTarget $chat $oid} row]
                || $row eq "" || [dict get $row own_id] eq ""} { return 0 }
        catch {$client message messagestore addAlias $chat $evid $oid}
        return 1
    }

    # A relation in CHAT names EVID, no row's here: when a <sent/> told it
    # is our message another device sent, that row takes it as an alias,
    # and the reactions kept on its XMPP id move onto it.
    method KnowOwnEvent {chat evid} {
        if {$evid eq "" || [$self TargetIsEvent $chat $evid]} return
        set oid [$self OidOfEvent $evid]
        if {$oid eq "" || ![$self OwnAlias $chat $oid $evid]} return
        if {[$self Has react/$oid]} { $self RekeyTarget $oid $evid }
    }

    # Our event of XMPP id OID in CHAT is Matrix's EVID (a <sent/> naming
    # an id this device did not send just now): our reaction event kept
    # under OID re-keyed to EVID, so a take-back from here redacts the
    # right event; the reactions to our message kept under OID (ours read
    # off its carbon by org.tacky.reacts_to_xmpp_id) moved under EVID,
    # where a peer's reaction to it is kept; and the pair remembered for a
    # carbon still to come (NoteReaction).
    method OwnEventId {chat oid evid} {
        if {$oid eq "" || [string index $evid 0] ne "\$" || [string index $oid 0] eq "\$"} return
        if {[$self Has reactev/$oid]} { $self RekeyReaction $oid $evid }
        if {[$self Has react/$oid]} { $self RekeyTarget $oid $evid }
        dict set EvOf $oid [list $chat $evid]
        if {[dict size $EvOf] > $::tacky::xmpp::client::matrix::EVOF_MAX} {
            set EvOf [dict remove $EvOf [lindex [dict keys $EvOf] 0]]
        }
    }
    # XMPP id -> {chat event id} of our events other devices sent, as the
    # gateway's <sent/> told them (the newest EVOF_MAX).
    variable EvOf {}

    # Our reaction event kept as OLD (its XMPP id) known as NEW.
    method RekeyReaction {old new} {
        set e [$self Get reactev/$old]
        set target [dict get $e target]
        set mxid [dict get $e mxid]
        set key [dict get $e key]
        set ops [list [$self DelOp reactev/$old] [$self PutOp reactev/$new $e]]
        set r [$self Get react/$target]
        if {[dict exists $r $mxid $key] && [dict get $r $mxid $key] eq $old} {
            dict set r $mxid $key $new
            lappend ops [$self PutOp react/$target $r]
        }
        $store commit $ops
    }

    # The reactions kept on target OLD (our message's XMPP id) moved onto
    # NEW (its event id), beside those kept there; a reaction kept on both
    # keeps NEW's.
    method RekeyTarget {old new} {
        set from [$self Get react/$old]
        set into [$self Get react/$new]
        set ops [list [$self DelOp react/$old]]
        dict for {mxid keys} $from {
            dict for {k ev} $keys {
                if {[dict exists $into $mxid $k]} continue
                dict set into $mxid $k $ev
                set e [$self Get reactev/$ev]
                if {$e ne ""} {
                    dict set e target $new
                    lappend ops [$self PutOp reactev/$ev $e]
                }
            }
        }
        lappend ops [$self PutOp react/$new $into]
        $store commit $ops
    }

    # =====================================================================
    # Receiving: room events (§2.5)
    # =====================================================================

    proc EventNode {stanza} {
        lindex [xsearch $stanza event -ns $::tacky::xmpp::client::matrix::NS] 0
    }

    # 1 for a stanza whose <event/> is megolm/0's between XMPP accounts: of
    # that namespace, a Megolm event, in a 1:1 chat (never a room's private
    # message) or a room's groupchat, and from no gateway.
    method NativeEvent {stanza} {
        set ev [EventNode $stanza]
        if {$ev eq "" || [dict getdef $ev ns ""] ne $::tacky::xmpp::client::matrix::NS} { return 0 }
        if {[xsearch $ev -get @type] ne "m.room.encrypted" || [$self FromGateway $stanza]} { return 0 }
        # A gateway names its events (megolm-0 §10); one between accounts
        # names nothing.
        if {[xsearch $ev -get @id] ne "" || [xsearch $ev -get @room] ne ""} { return 0 }
        if {[xsearch $stanza -get @type] eq "groupchat"} { return 1 }
        set peer [xsearch $stanza -get @from]
        if {[$self OwnStanza $stanza]} { set peer [xsearch $stanza -get @to] }
        if {$peer eq "" || [catch {jid norm [jid bare $peer]} pb]} { return 0 }
        expr {[catch {$client muc IsKnown $pb} room] || !$room}
    }

    # Whether a stanza's <event/> is one this module opens.
    method Admits {stanza} {
        expr {[$self FromGateway $stanza] || [$self NativeEvent $stanza]}
    }

    proc ToDeviceNode {stanza} {
        lindex [xsearch $stanza to-device -ns $::tacky::xmpp::client::matrix::NSM] 0
    }

    # Whether the node carries a Matrix event this module opens (Classify
    # treats it as sealed: its patches are read off what it opens to).
    method Sealed {node} {
        set ev [EventNode $node]
        if {[ToDeviceNode $node] ne ""} { return 1 }
        expr {$ev ne "" && [string trim [xsearch $ev -get body]] ne "" && [$self Admits $node]}
    }

    # From the message chain: the gateway's <sent/>, and every message with
    # an <event/> (a DM's, ours through a carbon) opened and handed to
    # message.tcl; 1 when claimed.
    method OnMessage {stanza} {
        # A to-device message between accounts (megolm-0 §3), or ours come
        # back as an error: no row.
        if {[ToDeviceNode $stanza] ne ""} { return [$self OnNativeToDevice $stanza] }
        # Our claim service's word of the pool keys it handed out (§4.1).
        set claimed [xsearch $stanza claimed -ns $::tacky::xmpp::client::matrix::NSM -get node]
        if {$claimed ne "" && [$self OnClaimed $stanza $claimed]} { return 1 }
        if {[xsearch $stanza -get @type] eq "error"} { return 0 }
        if {[xsearch $stanza sent -ns $::tacky::xmpp::client::matrix::NS -get node] ne ""} {
            set from [xsearch $stanza -get @from]
            if {![catch {jid norm [jid bare $from]} f] && $f eq [$self OwnGateway]} {
                $self OnSent $stanza
            }
            return 1
        }
        set ev [EventNode $stanza]
        if {$ev eq "" || ![$self Enabled]} { return 0 }
        # An <event/> from anyone but a gateway of ours is no Matrix event:
        # message.tcl takes the stanza as any other (the stranger rule and
        # all), its <event/> unopened (AUDIT-B B3).
        if {![$self Admits $stanza]} {
            jlog debug "matrix: an <event/> from [xsearch $stanza -get @from], no gateway of ours, left unopened"
            return 0
        }
        if {[catch {$self Open $stanza live} node opts]} { set node [$client message Unopened $stanza $node $opts] }
        if {$node ne ""} { $client message OnMessage $node }
        return 1
    }

    # A room's groupchat stanza (muc.tcl, before OMEMO's): opened, or "".
    method decryptRoom {room stanza} {
        if {[EventNode $stanza] eq "" || ![$self Enabled] || ![$self Admits $stanza]} { return $stanza }
        $self Open $stanza room
    }

    # An archived stanza (message.tcl Classify): opened, or "" to drop.
    method decryptForwarded {node {ts ""}} {
        # Opened already (the live chain hands message.tcl the node this
        # module made, a placeholder with its <event/> among them): as it is.
        if {[dict exists $node matrix_decrypted]} { return $node }
        if {[ToDeviceNode $node] ne ""} {
            $self OnNativeToDevice $node
            return ""
        }
        if {[EventNode $node] eq "" || ![$self Enabled] || ![$self Admits $node]} { return $node }
        if {[xsearch $node -get @type] eq "error"} { return $node }
        $self Open $node archive
    }

    # Whether a stanza with an <event/> is a gateway's of ours: its sender's
    # domain (for our own copy, a carbon or the archive's, its addressee's)
    # is the account's pinned gateway or a domain whose disco#info says
    # gateway/matrix, asked of our server's items and the roster's
    # transports only (AUDIT-B B3, B8).
    method FromGateway {stanza} {
        set peer [xsearch $stanza -get @from]
        if {[$self OwnStanza $stanza]} { set peer [xsearch $stanza -get @to] }
        if {$peer eq "" || [catch {jid domain $peer} d] || $d eq ""} { return 0 }
        set d [jid norm $d]
        expr {[dict getdef $Gw $d 0] eq "1" || ([$self A gw] ne "" && $d eq [jid norm [$self A gw]])}
    }

    # The chat a room event belongs to: a room's ?join chat, else the
    # peer's bare JID (ours to the gateway for our own carbon).
    method ChatOfStanza {stanza} {
        set from [xsearch $stanza -get @from]
        if {[xsearch $stanza -get @type] eq "groupchat"} {
            return [jid norm [jid bare $from]]?join
        }
        set me [jid norm [jid bare [$client cget -jid]]]
        if {![catch {jid norm [jid bare $from]} f] && $f eq $me} {
            return [jid norm [jid bare [xsearch $stanza -get @to]]]
        }
        return [jid norm [jid bare $from]]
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

    # The event's id, room, sender and type, and its content typed.
    method EventFacts {stanza ev} {
        set f [dict create type [xsearch $ev -get @type] id [xsearch $ev -get @id] \
            room [xsearch $ev -get @room] sender [xsearch $ev -get @sender] \
            redacts [xsearch $ev -get @redacts] content ""]
        if {[dict get $f room] eq ""} {
            dict set f room [xsearch $stanza x -ns p1:matrix -get @room_id]
        }
        set text [string trim [xsearch $ev -get body]]
        if {$text ne ""} { dict set f content [::tacky::xmpp::matrix::jparse $text] }
        return $f
    }

    # One stanza with an <event/> opened: a plaintext message for
    # message.tcl (marked matrix_decrypted, with an origin-id of the event id),
    # a placeholder (matrix_unreadable), the stanza unchanged (a plain
    # message, its event id added), or "" for what is no row (verification,
    # membership, encryption state, a redaction applied here).
    method Open {stanza ctx} {
        set ev [EventNode $stanza]
        if {[catch {$self EventFacts $stanza $ev} f]} {
            jlog inform "matrix: an event with no JSON dropped: $f"
            return ""
        }
        set chat [$self ChatOfStanza $stanza]
        set native [$self NativeEvent $stanza]
        if {$native} {
            set oid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
            if {$oid eq ""} { set oid [xsearch $stanza -get @id] }
            set f [$self NativeFill $stanza $chat $f $oid]
            if {$f eq ""} {
                jlog inform "matrix: a Megolm event in $chat with no id or no room dropped"
                return ""
            }
            # (Its row follows the room's own news, OnMucMembers, and every
            # send: a line read has nothing to add to it.)
            if {[$self RoomOf $chat] ne [dict get $f room] || ![$self Has room/[dict get $f room]]} {
                $self TakeNative $chat
            }
        }
        set room [dict get $f room]
        # A room id is the chat's own: an event naming a room another chat
        # holds changes nothing (AUDIT-B B3: room state was keyed by the id
        # alone).
        if {$room ne "" && ![$self RoomIsChats $room $chat]} {
            jlog inform "matrix: an event in $chat names a room of another chat; dropped"
            return ""
        }
        # Every room gets its row with its chat (a row an older build wrote
        # without it gets it), a second room of a chat too: a Matrix user's
        # second DM with us comes to the same JID. The chat keeps its first
        # room for sending; a second one's row is `alt`, which Load does not
        # take as the chat's room (an encrypted DM must not give way to a
        # plain one after a restart). The gateway's <room-info/> answer
        # (TakeRoomInfo) names the chat's room whatever this says.
        if {$room ne ""} {
            set first [dict getdef $JidRoom [Bare $chat] ""]
            if {$first eq ""} {
                dict set JidRoom [Bare $chat] $room
                set first $room
            }
            set r [$self Get room/$room]
            if {$r eq "" || [dict getdef $r jid ""] eq ""} {
                if {$r eq ""} {
                    set r [dict create direct [expr {![string match {*\?join} $chat]}] \
                        encrypted 0 algorithm "" members {}]
                    if {$native} {
                        dict set r native 1
                        dict set r members [dict get [$self NativeFacts $chat] members]
                    }
                }
                dict set r jid [Bare $chat]
                if {$first ne $room} { dict set r alt 1 }
                $self Put room/$room $r
            }
        }
        if {$room eq ""} { set room [dict getdef $JidRoom [Bare $chat] ""] }
        set etype [dict get $f type]
        set content [dict get $f content]
        switch -glob -- $etype {
            m.room.encrypted {
                if {$content eq ""} { return "" }
                # An encrypted event says the room is encrypted, whatever
                # this device had heard of it (a send must not go in clear).
                # (Between XMPP accounts only an event that opens says so:
                # anyone can send a stanza, and a chat once Megolm never goes
                # back, megolm-0 §5.1.)
                if {$room ne "" && !$native} {
                    set r [$self Get room/$room]
                    if {$r ne "" && ![dict getdef $r encrypted 0]} {
                        dict set r encrypted 1
                        dict set r algorithm $::tacky::xmpp::client::matrix::MEGOLM
                        $self Put room/$room $r
                        $self EmitState [Bare $chat]
                    }
                }
                set node [$self OpenMegolm $stanza $f $chat $room $ctx]
                if {$native && $node ne "" && [dict getdef $node matrix_unreadable ""] eq ""} {
                    $self NativeOpened $chat $room $f
                }
                return $node
            }
            m.room.message {
                if {$content ne "" && [::tacky::xmpp::matrix::jval $content msgtype] eq "m.key.verification.request"} {
                    if {$ctx ne "archive"} { $self SasRoom $chat $room $f m.room.message $content }
                    return ""
                }
                # A media event in the clear whose file is encrypted (or
                # whose mxc the gateway did not re-host): forwarded as its
                # JSON, opened here as the share it is.
                if {$content ne "" && [::tacky::xmpp::matrix::jval $content msgtype] in {m.image m.file m.audio m.video}} {
                    set m [::tacky::xmpp::matrix::media_of $content]
                    if {$m ne ""} { return [$self MediaNode $stanza $f $chat $m] }
                }
                # The gateway's plain mapping: its event id becomes the row's
                # origin-id, so a redaction and an edit can name it.
                return [$self WithEventId $stanza [dict get $f id]]
            }
            m.room.redaction {
                $self Redaction $chat $f
                return ""
            }
            m.room.encryption {
                if {$room ne ""} {
                    set r [$self Get room/$room]
                    if {![dict getdef $r encrypted 0]} {
                        dict set r encrypted 1
                        dict set r algorithm [::tacky::xmpp::matrix::jval $content algorithm]
                        foreach k {rotation_period_ms rotation_period_msgs} {
                            set v [::tacky::xmpp::matrix::jval $content $k]
                            if {$v ne ""} { dict set r $k $v }
                        }
                        $self Put room/$room $r
                        $self EmitState [Bare $chat]
                    }
                }
                return ""
            }
            m.room.member {
                if {$room ne "" && $content ne ""} {
                    set who [::tacky::xmpp::matrix::jval $content state_key]
                    if {$who eq ""} { set who [dict get $f sender] }
                    set ms [::tacky::xmpp::matrix::jval $content membership]
                    set r [$self Get room/$room]
                    set old [dict getdef $r members {}]
                    set new $old
                    if {$who ne "" && $ms ne ""} { dict set new $who $ms }
                    dict set r members $new
                    $self Put room/$room $r
                    if {$old ne $new} { $self MembersMoved $room $old $new }
                }
                return ""
            }
            m.key.verification.* {
                if {$ctx ne "archive"} { $self SasRoom $chat $room $f $etype $content }
                return ""
            }
            m.call.* {
                # A call's signalling in the clear in an encrypted chat is
                # no peer's: its SDP would name whoever wrote it (the
                # gateway) as the call's other end.
                if {[$self ChatWasEncrypted $chat]} {
                    jlog inform "matrix: a call event in the clear in the encrypted $chat ignored"
                    return ""
                }
                if {$content ne ""} { $self CallEvent $chat $room $f $etype $content $stanza $ctx }
                return ""
            }
        }
        return ""
    }

    # The stanza with an origin-id of the event id (when it has none).
    proc WithEventIdNode {stanza evid} {
        if {$evid eq ""} { return $stanza }
        set kids [lmap c [dict get $stanza children] {
            if {[dict get $c tag] eq "origin-id"} continue
            set c
        }]
        lappend kids [Node origin-id [dict create id $evid] {} "" urn:xmpp:sid:0]
        dict set stanza children $kids
        return $stanza
    }
    method WithEventId {stanza evid} { WithEventIdNode $stanza $evid }

    # A Megolm event: its session found, decrypted, checked; the plaintext
    # as a message node, or a placeholder when the key is not here.
    method OpenMegolm {stanza f chat room ctx} {
        set evid [dict get $f id]
        if {[catch {::tacky::xmpp::matrix::megolm_body [dict get $f content]} b]} {
            jlog inform "matrix: a malformed Megolm event in $chat dropped: $b"
            return ""
        }
        set sid [dict get $b session_id]
        if {$room eq ""} {
            # Our own send through a carbon names no room: the session does
            # (its plaintext's room_id is still checked against it).
            set room [$self RoomOfSession $sid]
            if {$room ne ""} {
                dict set JidRoom [Bare $chat] $room
                set r [$self Get room/$room]
                if {$r ne "" && [dict getdef $r jid ""] eq ""} {
                    dict set r jid [Bare $chat]
                    $self Put room/$room $r
                }
            }
        }
        dict set LinesKnown [Bare $chat] 1
        set k megolm_in/$room/$sid
        set rec [$self Get $k]
        if {$rec eq ""} {
            # Waiting, by its event id (our own send through a carbon has
            # none: by its XMPP id).
            set pid [if {$evid ne ""} {string cat $evid} else {string cat [xsearch $stanza -get @id]}]
            if {$pid ne ""} { $self AddPending $room $sid $chat $pid [dict get $b sender_key] }
            # (Not said while a to-device message waits for the read of its
            # sender's keys: the room key is most likely that one, a
            # moment behind its event, and the row opens in place.)
            if {($ctx eq "live" || $ctx eq "room") && "asked" ni [dict values $Aside]} {
                $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason no_key -code no_session \
                    -text "The key to this message has not arrived yet."
            }
            return [$self Placeholder $stanza $evid]
        }
        set rec0 $rec
        set rec [$self Binding $rec0 [KeyOfEvent $rec0 $b $f]]
        set r [$self DecryptWith $rec $b $room]
        if {[dict get $r verdict] ne "ok"} {
            if {[dict get $r code] eq "unknown_index"} {
                # An own verified device may hold the session from further back.
                set pid [if {$evid ne ""} {string cat $evid} else {string cat [xsearch $stanza -get @id]}]
                if {$pid ne ""} { $self AddPending $room $sid $chat $pid [dict get $b sender_key] }
            }
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason [dict get $r verdict] \
                -code [dict get $r code] -text [dict get $r text]
            if {[dict get $r verdict] eq "crypto"} { return [$self Placeholder $stanza $evid] }
            return ""
        }
        set idx [dict get $r index]
        lassign [$self Refusal $stanza $f $chat $room $rec $idx] why text code
        if {$why eq "replay"} {
            jlog inform "matrix: a Megolm index replayed in $chat dropped"
            return ""
        }
        if {$why eq "sender" && [dict get $rec sender_key] ne [dict get $b sender_key]} {
            # Another sender than the binding's, under a sender key no
            # binding of this session is held for: the row stays a
            # placeholder, opened if the binding that sender's device brings
            # comes later (AUDIT-B B4: never dropped). Under the binding's
            # own key it is refused (below).
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason check -code $code -text $text
            set pid [if {$evid ne ""} {string cat $evid} else {string cat [xsearch $stanza -get @id]}]
            if {$pid ne ""} { $self AddPending $room $sid $chat $pid [dict get $b sender_key] }
            return [$self Placeholder $stanza $evid]
        }
        if {$why ne ""} {
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason check -code $code -text $text
            return ""
        }
        if {![$self NativeIdOk $f [dict get $r plain]]} {
            $client emit matrix <DecryptFailed> -jid [Bare $chat] -reason check -code other_id \
                -text "A message came under another id than its own."
            return ""
        }
        $self NoteSeen $k $idx $evid
        set sm [dict get $rec mxid]
        if {$sm ne "" && [dict get $rec device] ne ""} {
            set dk device/$sm/[dict get $rec device]
            set d [$self Get $dk]
            if {$d ne ""} {
                # (To the minute: a commit a line is dear.)
                set now [tacky::clock milliseconds]
                if {abs($now - [dict getdef $d last_used 0]) >= 60000} {
                    dict set d last_used $now
                    $self Put $dk $d
                }
            }
        }
        $self Plaintext $stanza $f $chat $room [dict get $r plain] [$self RowFp $rec $stanza $chat $f] $ctx
    }

    # Why a decrypted Megolm event may not stand as its stanza has it, as
    # {why text code} ({} when it may; CODE <DecryptFailed>'s `code`):
    # `replay` for its index seen under another event id; `sender` for a
    # sender the gateway names otherwise than the binding's, or none but
    # in our own copies (the row waits for another binding, AUDIT-B
    # B3/B4); `check` for a room bound to another chat, an event with no
    # id that is not our own carbon, or a stanza whose author (the DM's
    # peer, the room occupant, us) is not the user whose device sent the
    # room key (rule 3: the row must not show one user's words under
    # another's name).
    method Refusal {stanza f chat room rec idx} {
        set evid [dict get $f id]
        set sm [dict get $rec mxid]
        set from [xsearch $stanza -get @from]
        set me [jid norm [jid bare [$client cget -jid]]]
        set fromOwn [expr {![catch {jid norm [jid bare $from]} fb] && $fb eq $me}]
        set rr [$self Get room/$room]
        if {$rr ne "" && [dict getdef $rr jid ""] ne "" && [dict get $rr jid] ne [Bare $chat]} {
            return [list check "This message names another chat's room." other_chat]
        }
        set seen [dict getdef $rec seen {}]
        if {$evid ne "" && [dict exists $seen $idx] && [dict get $seen $idx] ne $evid} {
            return [list replay "" replay]
        }
        # An index at or below the highest one the record let go is not
        # known any more: refused as a replay could not be told from it.
        set floor [dict getdef $rec seen_floor -1]
        if {$evid ne "" && ![dict exists $seen $idx] && $idx <= $floor} {
            return [list replay "" replay]
        }
        if {$evid eq "" && !$fromOwn} {
            return [list check "A message came without its event id." no_event_id]
        }
        set sender [dict get $f sender]
        if {$sender eq "" && !$fromOwn} {
            return [list sender "A message named no sender." no_sender]
        }
        if {$sender ne "" && $sm ne "" && $sender ne $sm} {
            return [list sender "A message claimed another sender than its key's." other_sender]
        }
        if {$sm eq ""} { return {} }
        if {$fromOwn} {
            set author [$self OwnMxid]
        } elseif {[dict getdef $f native 0]} {
            set author [$self NativeAuthor $stanza $chat]
        } elseif {[xsearch $stanza -get @type] eq "groupchat"} {
            set author "@[jid resource $from]"
        } else {
            set author [JidMxid [jid norm [jid bare $from]]]
        }
        if {$author ne $sm} {
            return [list check "A message came under another sender's name than its key's." other_author]
        }
        return {}
    }

    # Index IDX of the inbound session at K seen as event EVID (on the row
    # as stored: an event may have opened under one of its alts).
    method NoteSeen {k idx evid} {
        set rec [$self Get $k]
        if {$rec eq ""} return
        set seen [dict getdef $rec seen {}]
        if {$evid eq "" || [dict exists $seen $idx]} return
        dict set seen $idx $evid
        if {[dict size $seen] > $::tacky::xmpp::client::matrix::SEEN_MAX} {
            # The lowest index let go, the floor below which none is taken.
            set low [lindex [lsort -integer [dict keys $seen]] 0]
            set seen [dict remove $seen $low]
            if {$low > [dict getdef $rec seen_floor -1]} { dict set rec seen_floor $low }
        }
        dict set rec seen $seen
        $self Put $k $rec
    }

    # The room an inbound session SID is of, "" when it is not here.
    method RoomOfSession {sid} {
        # Only the keys of SID's last part (Sfx), not every session's.
        foreach k [lsort [dict keys [dict getdef $Sfx [lindex [split $sid /] end] {}]]] {
            if {[string range $k end-[string length $sid] end] eq "/$sid"} {
                return [string range $k 10 end-[expr {[string length $sid] + 1}]]
            }
        }
        return ""
    }

    # The inbound session record REC as the binding an event's own
    # sender_key names, when another device brought the same session id
    # (OnRoomKey's alts); REC itself otherwise.
    method Binding {rec senderKey} {
        if {$senderKey eq "" || [dict get $rec sender_key] eq $senderKey} { return $rec }
        set a [dict getdef [dict getdef $rec alts {}] $senderKey ""]
        if {$a eq ""} { return $rec }
        dict merge $rec $a
    }

    # The sender key the event F of body B names; where it names none (Matrix
    # has deprecated the field), that of the binding of the session REC which
    # a device of F's sender brought, "" for none beside the first. Whose the
    # event is stays Refusal's to judge.
    proc KeyOfEvent {rec b f} {
        set key [dict get $b sender_key]
        set sender [dict get $f sender]
        if {$key ne "" || $sender eq "" || [dict getdef $rec mxid ""] eq $sender} { return $key }
        dict for {k a} [dict getdef $rec alts {}] {
            if {[dict getdef $a mxid ""] eq $sender} { return $k }
        }
        return ""
    }

    # 1 for our own stanza (a carbon or the archive's copy of our send).
    method OwnStanza {stanza} {
        expr {![catch {jid norm [jid bare [xsearch $stanza -get @from]]} f]
            && $f eq [jid norm [jid bare [$client cget -jid]]]}
    }

    # {verdict ok plain P index I} | {verdict crypto|check code C text T},
    # C <DecryptFailed>'s `code`: session_damaged (the stored session does
    # not load), unknown_index (the session we hold starts after this
    # message: a key forwarded or shared from a later index), bad_message
    # (it does not open under the session: altered, or not Megolm),
    # other_room (its plaintext names another room).
    method DecryptWith {rec b room} {
        if {[catch {::tacky::olm inbound from_bytes [binary decode base64 [dict get $rec pickle]]} h]} {
            return [dict create verdict crypto code session_damaged text "The key to this message is damaged."]
        }
        set err [catch {::tacky::olm inbound decrypt $h [dict get $b ciphertext]} r opts]
        ::tacky::olm inbound free $h
        if {$err} {
            # The binding's STATUS for an index before the session's first
            # (vodozemac's UnknownMessageIndex, tacky_olm.h's E_STATE).
            if {[lindex [dict getdef $opts -errorcode {}] end] eq "STATE"} {
                return [dict create verdict crypto code unknown_index \
                    text "This device holds the key to later messages only, not to this one."]
            }
            return [dict create verdict crypto code bad_message text "This message could not be decrypted."]
        }
        if {[catch {::tacky::xmpp::matrix::megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] $room} p]} {
            return [dict create verdict check code other_room text "This message names another room."]
        }
        dict create verdict ok plain $p index [dict get $r index]
    }

    # The placeholder of an event whose key is not here: the stanza's
    # routing, the <event/> kept (raw_xml holds the ciphertext for the
    # decryption in place), the event id as origin-id.
    method Placeholder {stanza evid} {
        set kids [Kept $stanza]
        lappend kids [Node body {} {} $::tacky::xmpp::client::matrix::PLACEHOLDER]
        lappend kids [EventNode $stanza]
        if {$evid ne ""} { lappend kids [Node origin-id [dict create id $evid] {} "" urn:xmpp:sid:0] }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        dict set n matrix_decrypted 1
        dict set n matrix_unreadable matrix_key
        dict set n sender_fp ""
        return $n
    }

    # A decrypted plaintext {type content room_id} as the message it says.
    method Plaintext {stanza f chat room p senderEd ctx} {
        set etype [::tacky::xmpp::matrix::jval $p type]
        set c [::tacky::xmpp::matrix::jget $p content]
        # Some clients put an event's relation in the clear alone, where the
        # spec has it; the sealed one counts when both are there. The clear
        # one is the gateway's and the homeservers' word: it makes an edit
        # only of what its sender sealed as one (m.new_content), or they
        # could turn any new message into a correction of an earlier one.
        set rel [::tacky::xmpp::matrix::jget [dict get $f content] m.relates_to]
        if {$rel ne "" && $c ne "" && ![dict getdef $f native 0] && [::tacky::xmpp::matrix::jget $c m.relates_to] eq ""
                && ([::tacky::xmpp::matrix::jval $rel rel_type] ne "m.replace"
                    || [::tacky::xmpp::matrix::jget $c m.new_content] ne "")} {
            set c [::tacky::xmpp::matrix::jput $c m.relates_to $rel]
        }
        switch -glob -- $etype {
            m.room.message {}
            m.room.redaction {
                # A retraction between XMPP accounts rides inside Megolm
                # (megolm-0 §6): its sender's own events only (MayRedact
                # with a room that has no levels).
                # One whose key came late is applied then.
                if {[dict getdef $f native 0]} {
                    dict set f redacts [::tacky::xmpp::matrix::jval $c redacts]
                    dict set f content ""
                    dict set f sender [$self MxidOfEd $senderEd]
                    $self Redaction $chat $f 1
                }
                return ""
            }
            m.reaction {
                return [$self ReactionNode $stanza $f $chat $c $senderEd]
            }
            m.sticker {
                return [$self StickerNode $stanza $f $c $senderEd]
            }
            m.key.verification.* {
                if {$ctx ne "archive"} { $self SasRoom $chat $room $f $etype $c }
                return ""
            }
            m.call.notify - m.rtc.notification - org.matrix.msc4075.rtc.notification -
            org.matrix.msc4075.call.notify - org.matrix.msc4310.rtc.decline {
                # A MatrixRTC ring or decline sealed in Megolm
                # (matrixrtc.tcl), as Element may send one in an encrypted
                # room.
                if {$c ne "" && [$client has matrixrtc]} {
                    $client matrixrtc OnRoomEvent $chat $room $f $etype $c $ctx
                }
                return ""
            }
            m.call.* {
                if {$c ne ""} { $self CallEvent $chat $room $f $etype $c $stanza $ctx }
                return ""
            }
            default { return "" }
        }
        set msgtype [::tacky::xmpp::matrix::jval $c msgtype]
        if {$msgtype eq "m.key.verification.request"} {
            if {$ctx ne "archive"} { $self SasRoom $chat $room $f m.room.message $c }
            return ""
        }
        set kids [Kept $stanza]
        set mc $c
        set mshift 0
        set rel [::tacky::xmpp::matrix::jget $c m.relates_to]
        set body [::tacky::xmpp::matrix::jval $c body]
        set evid [dict get $f id]
        if {[::tacky::xmpp::matrix::jval $rel rel_type] eq "m.replace"} {
            set nc [::tacky::xmpp::matrix::jget $c m.new_content]
            if {$nc ne ""} {
                set mc $nc
                set body [::tacky::xmpp::matrix::jval $nc body]
                set msgtype [::tacky::xmpp::matrix::jval $nc msgtype]
            }
            # The event it replaces; our own devices also name our row by
            # its XMPP id, which is all a device that read our send through
            # a carbon knows it by.
            set target [::tacky::xmpp::matrix::jval $rel event_id]
            set xTarget [::tacky::xmpp::matrix::jval $c org.tacky.replaces_xmpp_id]
            if {$xTarget ne "" && ($target eq "" || ![$self TargetIsEvent $chat $target])} {
                set target $xTarget
            }
            lappend kids [Node replace [dict create id $target] {} "" urn:xmpp:message-correct:0]
        } else {
            set reply [::tacky::xmpp::matrix::jval $rel m.in_reply_to event_id]
            if {$reply ne ""} {
                $self KnowOwnEvent [Bare $chat] $reply
                lappend kids [Node reply [dict create id $reply] {} "" urn:xmpp:reply:0]
                set body [StripReplyFallback $body]
            }
        }
        # A file (phase 2): its share, the body the url as any share's; a
        # media message with neither url nor file is named and no more.
        set media ""
        if {$msgtype in {m.image m.file m.audio m.video}} {
            set media [::tacky::xmpp::matrix::media_of $c]
        }
        switch -- $msgtype {
            m.text - m.notice - "" {}
            m.emote { set body "/me $body"; set mshift 4 }
            m.location {
                # A place (since 1.3.0): a XEP-0080 <geoloc/> as from an
                # XMPP peer, the body our own form of it (LocationBody);
                # one with no valid point is named as any other msgtype.
                set loc [::tacky::xmpp::matrix::location_of $c]
                if {$loc ne ""} {
                    if {[dict get $loc description] eq ""} { dict unset loc description }
                    lappend kids [GeolocNode $loc]
                    set body [LocationBody $loc]
                } else {
                    set body [string trim "\[$msgtype\] $body"]
                }
            }
            default {
                if {$media ne ""} {
                    lappend kids [MediaShare $media]
                    # Its caption (MSC2530: a body beside the filename) is
                    # the row's body, as an album's one-message caption
                    # lands; the url otherwise, as any share's.
                    set body [string trim [StripReplyFallback [dict get $media caption]]]
                    if {$body eq ""} { set body [dict get $media url] }
                } else {
                    set body [string trim "\[$msgtype\] $body"]
                }
            }
        }
        lappend kids [Node body {} {} $body]
        # Whom it names, between XMPP accounts.
        if {[dict getdef $f native 0]} {
            lappend kids {*}[$self MentionKids $mc [string range $body $mshift end] $mshift]
        }
        lappend kids [Node encryption [dict create namespace $::tacky::xmpp::client::matrix::NS name Matrix] \
            {} "" $::tacky::xmpp::client::matrix::NS_EME]
        if {$evid ne ""} {
            lappend kids [Node origin-id [dict create id $evid] {} "" urn:xmpp:sid:0]
        }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        dict set n matrix_decrypted 1
        dict set n sender_fp $senderEd
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # An m.sticker opened (since 1.3.0): a XEP-0449 sticker row as from an
    # XMPP peer -- the picture its share (EncryptedFile or plain mxc), no
    # pack, the body its name -- or, with no well-formed picture, text
    # naming it.
    method StickerNode {stanza f c senderEd} {
        set kids [Kept $stanza]
        set m [::tacky::xmpp::matrix::sticker_of $c]
        set name [::tacky::xmpp::matrix::jval $c body]
        if {$m ne ""} {
            lappend kids [Node sticker {} {} "" urn:xmpp:stickers:0] [MediaShare $m]
            set body $name
        } else {
            set body [string trim "\[m.sticker\] $name"]
        }
        lappend kids [Node body {} {} $body]
        lappend kids [Node encryption [dict create namespace $::tacky::xmpp::client::matrix::NS name Matrix] \
            {} "" $::tacky::xmpp::client::matrix::NS_EME]
        if {[dict get $f id] ne ""} {
            lappend kids [Node origin-id [dict create id [dict get $f id]] {} "" urn:xmpp:sid:0]
        }
        set n [Node message [dict get $stanza attrs] $kids "" [StanzaNs $stanza]]
        dict set n matrix_decrypted 1
        dict set n sender_fp $senderEd
        if {[dict exists $stanza archived]} { dict set n archived [dict get $stanza archived] }
        return $n
    }

    # Whether a row of CHAT carries event id EVID.
    method TargetIsEvent {chat evid} {
        if {$evid eq ""} { return 0 }
        expr {[$client message messagestore rowByTarget $chat $evid] ne ""}
    }

    # A Matrix reply's body starts with the quote of what it answers
    # ("> <@user> ..." lines, then an empty line): gone, the reply says it.
    proc StripReplyFallback {body} {
        set lines [split $body \n]
        if {![string match "> *" [lindex $lines 0]]} { return $body }
        set i 0
        while {$i < [llength $lines] && [string match ">*" [lindex $lines $i]]} { incr i }
        if {$i < [llength $lines] && [lindex $lines $i] eq ""} { incr i }
        join [lrange $lines $i end] \n
    }

    # A placeholder decrypted in place, now its key is here (rule 2). Under
    # the same checks as the live path (OpenMegolm): the binding the event's
    # sender_key names, the gateway's sender against it, the index not seen
    # under another event. What the plaintext is decides the row: a message
    # opens in place (<Edited>); an edit or a reaction is handed to
    # message.tcl's patch path (ParsePatch: the correction's author and
    # sending key checked against its target's, as for a live one, AUDIT-B
    # B2) and the placeholder, no message of its own, is put away
    # (matrixHandled: kept, shown nowhere, <Removed>); so is one of an event
    # that is no row (a call's or a verification's, B13). Answers `early` for
    # one from before the first index of the key held.
    # An id may have more than one placeholder: each is judged by itself.
    method DecryptInPlace {chat evid} {
        set early ""
        foreach row [$client message messagestore rowsByTarget $chat $evid] {
            if {[dict get $row unreadable] ne "matrix_key"} continue
            if {[catch {$self OpenRow $chat $evid $row} r]} {
                jlog inform "matrix: a placeholder of $chat stays: $r"
            } elseif {$r eq "early"} {
                set early early
            }
        }
        return $early
    }
    # One of them, ROW.
    method OpenRow {chat evid row} {
        set rowTs [dict get $row timestamp]
        set stanza [::tacky::core::xml::parse [dict get $row raw_xml]]
        set ev [EventNode $stanza]
        if {$ev eq ""} return
        set f [$self EventFacts $stanza $ev]
        if {[$self NativeEvent $stanza]} {
            # The placeholder kept the event's id ("$" and the origin-id).
            set f [$self NativeFill $stanza $chat $f [string range $evid 1 end]]
            if {$f eq ""} return
        }
        set room [dict get $f room]
        if {$room eq ""} { set room [dict getdef $JidRoom [Bare $chat] ""] }
        set b [::tacky::xmpp::matrix::megolm_body [dict get $f content]]
        if {$room eq ""} { set room [$self RoomOfSession [dict get $b session_id]] }
        set k megolm_in/$room/[dict get $b session_id]
        set rec0 [$self Get $k]
        if {$rec0 eq ""} return
        set rec [$self Binding $rec0 [KeyOfEvent $rec0 $b $f]]
        set r [$self DecryptWith $rec $b $room]
        if {[dict get $r verdict] ne "ok"} {
            $self RowText $chat $rowTs [dict get $r text]
            return [expr {[dict get $r code] eq "unknown_index" ? "early" : ""}]
        }
        # The checks of a live event (Refusal), which a late key must not
        # bypass.
        lassign [$self Refusal $stanza $f $chat $room $rec [dict get $r index]] why text
        if {$why eq "sender" && [dict get $rec sender_key] ne [dict get $b sender_key]} {
            # Waiting again: the binding of the sender's own device may come.
            $self RowText $chat $rowTs $text
            $self AddPending $room [dict get $b session_id] $chat $evid [dict get $b sender_key]
            return
        }
        if {$why ne ""} {
            $self RowText $chat $rowTs [if {$why eq "replay"} {string cat "This message repeats an earlier one."} else {string cat $text}]
            return
        }
        if {![$self NativeIdOk $f [dict get $r plain]]} {
            $self RowText $chat $rowTs "This message came under another id than its own."
            return
        }
        if {[dict getdef $f native 0]} { $self NativeOpened $chat $room $f }
        $self NoteSeen $k [dict get $r index] [dict get $f id]
        set fp [$self RowFp $rec $stanza $chat $f]
        set node [$self Plaintext $stanza $f $chat $room [dict get $r plain] $fp inplace]
        if {$node eq ""} {
            $self Handled $chat $rowTs
            return
        }
        if {[xsearch $node reactions -ns urn:xmpp:reactions:0 -get node] ne ""
                || [xsearch $node replace -ns urn:xmpp:message-correct:0 -get node] ne ""} {
            set v [$client message ParsePatch $chat $node $rowTs [list "" "" [dict get $f id]]]
            switch -- [dict getdef $v verdict ""] {
                reaction {
                    $self Handled $chat $rowTs
                    $client message ApplyReactionVerdict $chat $v
                    return
                }
                edit {
                    $self Handled $chat $rowTs
                    $client message ApplyEditVerdict $chat $v
                    return
                }
                drop {
                    $self Handled $chat $rowTs
                    return
                }
            }
            # A correction its sender may not make: what it says is shown as
            # that sender's own message, as on the live path.
        }
        set body [xsearch $node body -get body]
        set replyId [xsearch $node reply -ns urn:xmpp:reply:0 -get @id]
        # A place or a sticker it opened to (since 1.3.0) on the row too.
        set columns [dict create location [ParseLocation $node $body] \
            sticker [expr {[xsearch $node sticker -ns urn:xmpp:stickers:0 -get node] ne ""}] \
            mentions [$client message MessageMentions $chat $node $body {}]]
        set ts [$client message messagestore matrixOpened $chat $rowTs $body \
            $fp [::tacky::core::xml::write $node] $replyId $columns]
        if {$ts ne ""} {
            # A file's share: its attachment on the row too.
            set atts [ExtractSfsAttachments $node $body]
            if {[llength $atts]} {
                set atts [$self TakeThumbs $chat $atts [xsearch $stanza -get @from] \
                    [dict getdef $row occupant_id ""] $evid [dict get $row from_jid]]
                $client message messagestore setP2pRow $chat $ts -attachments $atts
            }
            if {[$client message MentionsMe $chat $body [dict get $row own_id] [dict get $row from_resource] \
                    [dict get $columns mentions] $replyId]} {
                $client message messagestore setMentionsMe $chat $ts 1
            }
            $client message EmitMessagePatch $chat $ts
        }
    }

    # A placeholder that opened to no message of its own (an edit, a
    # reaction, a call's or a verification's event): kept, shown nowhere.
    method Handled {chat ts} {
        if {[$client message messagestore matrixHandled $chat $ts] ne ""} {
            $client emit message <Removed> -jid $chat -timestamp $ts
        }
    }

    # A placeholder's body says why it stays unread.
    method PlaceholderText {chat evid text} {
        foreach row [$client message messagestore rowsByTarget $chat $evid] {
            if {[dict get $row unreadable] eq "matrix_key"} { $self RowText $chat [dict get $row timestamp] $text }
        }
    }
    method RowText {chat ts text} {
        set ts [$client message messagestore matrixPlaceholderText $chat $ts $text]
        if {$ts ne ""} { $client message EmitMessagePatch $chat $ts }
    }

    # m.room.redaction: the row it names is retracted, what it said kept as
    # its revision (rule 1) -- when the redactor may (AUDIT2 L4/B18: the
    # gateway forwards a redaction of an event it does not hold unjudged):
    # the row's own sender, or a member at the room's redact level per its
    # last <room-info/>, asked again first when it is five minutes old or
    # says no levels. A reaction event the same way, its sender for the
    # row's.
    method Redaction {chat f {asked 0}} {
        set target [dict get $f redacts]
        if {$target eq "" && [dict get $f content] ne ""} {
            set target [::tacky::xmpp::matrix::jval [dict get $f content] redacts]
        }
        if {$target eq ""} return
        set redactor [dict get $f sender]
        set room [dict get $f room]
        if {$room eq ""} { set room [dict getdef $JidRoom [Bare $chat] ""] }
        if {[$self Has reactev/$target]} {
            # A reaction event of this chat's only (the id was looked up
            # across every chat, AUDIT-B B3).
            set re [$self Get reactev/$target]
            set rc [dict getdef $re chat ""]
            if {$rc ne "" && $rc ne [Bare $chat]} return
            set author [dict getdef $re mxid ""]
            set undo [list $self Unreact $chat $target]
        } else {
            set row [$client message messagestore rowByTarget $chat $target]
            if {$row eq ""} {
                jlog debug "matrix: a redaction of an event not here ($target in $chat)"
                return
            }
            if {[dict get $row retracted]} return
            set author [$self RowMxid $chat $row]
            set undo [list $self RetractRow $chat [dict get $row timestamp]]
        }
        switch -- [$self MayRedact $room $redactor $author $asked] {
            1 { {*}$undo }
            0 {
                jlog inform "matrix: a redaction of $target in $chat by $redactor refused: not its sender, under the room's redact level"
            }
            ask {
                $self RoomInfo $chat [mymethod OnRedactionRoomInfo $chat $f]
            }
        }
    }

    # RoomInfo's answer (whatever it was) for a redaction waiting on it: the
    # redaction judged again with the room's facts as they are now.
    method OnRedactionRoomInfo {chat f args} {
        $self Redaction $chat $f 1
    }

    # The row at TS retracted, and said so.
    method RetractRow {chat ts} {
        set ts [$client message Retract $chat $ts]
        if {$ts ne ""} { $client message EmitRetracted $chat $ts }
    }

    # Whether REDACTOR may redact an event of AUTHOR's in ROOM: 1, 0, or
    # ask (the room's levels are stale or unknown and were not asked yet).
    method MayRedact {room redactor author asked} {
        if {$redactor eq ""} { return 0 }
        if {$author ne "" && $redactor eq $author} { return 1 }
        if {$room eq ""} { return 0 }
        set r [$self Get room/$room]
        set level [dict getdef $r redact ""]
        set fresh [expr {$r ne "" && [tacky::clock milliseconds] - [dict getdef $Fresh $room 0] < 300000}]
        if {($level eq "" || !$fresh) && !$asked} { return ask }
        if {$level eq ""} { return 0 }
        expr {[dict getdef [dict getdef $r powers {}] $redactor 0] >= $level}
    }

    # The MXID a row was sent by: ours for our own, a room occupant's nick
    # (the MXID without its @, as the gateway makes it), else the MXID the
    # sender's JID was made of.
    method RowMxid {chat row} {
        set from [dict get $row from_jid]
        set me [jid norm [jid bare [$client cget -jid]]]
        if {![catch {jid norm [jid bare $from]} fb] && $fb eq $me} { return [$self OwnMxid] }
        if {![$self IsMatrix $chat]} {
            # Between XMPP accounts: the user of the device that sent it.
            return [$self MxidOfEd [dict getdef $row sender_fp ""]]
        }
        if {[string match {*\?join} $chat] || [RoomShaped [Bare $chat]]} {
            set nick [dict get $row from_resource]
            if {[string first : $nick] > 0} { return @$nick }
            return ""
        }
        if {[catch {jid norm [jid bare $from]} fb]} { return "" }
        JidMxid $fb
    }

    # Who wrote a row whose sender_fp names no device: RowMxid at a gateway;
    # between XMPP accounts by its JID, or by the one the room showed.
    method RowAuthor {chat row} {
        if {[$self IsMatrix $chat]} { return [$self RowMxid $chat $row] }
        set real [dict get $row from_jid]
        if {[string match {*\?join} $chat] || [RoomShaped [Bare $chat]]} {
            set real [$self ShownAs $chat [RowNick $row] [dict getdef $row occupant_id ""]]
        }
        if {$real eq "" || [catch {jid norm [jid bare $real]} b]} { return "" }
        $self MxidOfJid $b
    }

    # Whether a row's sending device is not trusted now (messagestore's
    # -sendertrustcmd for `encryption matrix`): blocked, or unverified on a
    # user who is verified, by the master key or by a device (UserVerified):
    # one a send would give no key to.
    method senderUntrusted {fromJid fp} {
        if {$fp eq ""} { return 0 }
        # Every device/ row of that ed25519 key (Ed): where two devices are
        # of one key, which of them wrote is not known, and one that is not
        # trusted is enough.
        set known [dict keys [dict getdef $Ed $fp {}]]
        foreach k $known {
            set trust [dict get [$self Get $k] trust]
            if {$trust eq "blocked"} { return 1 }
            if {$trust eq "verified" || $k eq "device/[$self OwnMxid]/[$self OwnDevice]"} continue
            if {[$self UserVerified [join [lrange [split $k /] 1 end-1] /]]} { return 1 }
        }
        # One its user's node lists no more, as it was last known.
        set gone [dict keys [dict getdef $EdGone $fp {}]]
        foreach k $gone {
            if {[dict getdef [$self Get $k] trust ""] eq "blocked"} { return 1 }
        }
        if {[llength $known] || [llength $gone]} { return 0 }
        # One only a forward names, of a device we never saw: until its user's
        # node shows it, nothing but the forward says whose it is.
        return [dict exists $UnownedEd $fp]
    }

    # The ed25519 keys (each -> 1) of the forwarded sessions filed with no
    # owner known: Load finds them, OnRoomKey adds to them. (None is taken
    # out: one whose device is known since is asked of Ed first.)
    variable UnownedEd {}
    method NoteUnowned {rec} {
        if {[dict getdef $rec forwarded 0] && [dict getdef $rec mxid ""] eq ""
                && ![dict getdef $rec backup 0]} {
            dict set UnownedEd [dict get $rec ed25519] 1
        }
    }

    # =====================================================================
    # SAS verification (§3.4)
    # =====================================================================

    # Our keys a .mac covers, and the peer's we check theirs against.
    method OurSasKeys {} {
        set id [::tacky::olm account identity $Acc]
        set out [dict create ed25519:[$self OwnDevice] [dict get $id ed25519]]
        set pub [dict getdef [$self XsignPublic] master ""]
        if {$pub ne ""} { dict set out ed25519:$pub $pub }
        return $out
    }

    method TheirSasKeys {mxid dev} {
        set out [dict create]
        set d [$self Get device/$mxid/$dev]
        if {$d ne ""} { dict set out ed25519:$dev [dict get $d ed25519] }
        set m [dict getdef [$self Get user/$mxid] master ""]
        if {$m ne ""} { dict set out ed25519:$m $m }
        return $out
    }

    # The SAS's facts as the wire carries them (MatrixSas, <Sas>).
    method SasView {key} {
        set e [dict get $Sas $key]
        set d [::tacky::xmpp::matrix::sas describe [dict get $e s]]
        set stage [dict get $d stage]
        if {$stage eq "new"} { set stage requested }
        if {$stage eq "accepted"} { set stage started }
        set emoji {}
        foreach i [dict get $d emoji] {
            lassign [lindex $::tacky_calls::SAS_EMOJI $i] ch name
            lappend emoji [dict create emoji $ch name $name]
        }
        dict create txn $key mxid [dict get $e mxid] \
            device [dict get [dict get $e s] them device] stage $stage \
            emoji $emoji decimal [dict get $d decimal] reason [dict get $d code]
    }

    method EmitSas {key} {
        set v [$self SasView $key]
        $client emit matrix <Sas> -txn $key -mxid [dict get $v mxid] -device [dict get $v device] \
            -stage [dict get $v stage] -emoji [dict get $v emoji] -decimal [dict get $v decimal] \
            -reason [dict get $v reason]
    }

    # One step's answer: the state kept, its events sent, the user told.
    method SasStep {key r} {
        if {![dict exists $Sas $key]} return
        set before [dict get [dict get $Sas $key] s stage]
        dict set Sas $key s [dict get $r state]
        set e [dict get $Sas $key]
        foreach out [dict get $r out] {
            lassign $out etype content
            $self SasSend $e $etype $content
        }
        set after [dict get $e s stage]
        if {$before ne $after || [llength [dict get $r out]]} { $self EmitSas $key }
        if {$after eq "done" && ![dict getdef $e applied 0]} {
            dict set Sas $key applied 1
            $self SasApply $key
        }
        if {$after in {done cancelled}} {
            catch {::tacky::xmpp::matrix::sas free [dict get $e s]}
            if {![dict exists $Sas $key ended_at]} { dict set Sas $key ended_at [tacky::clock milliseconds] }
        }
    }

    method SasSend {e etype content} {
        set s [dict get $e s]
        if {[dict get $s transport] eq "to_device"} {
            $self ToDevice $etype [list [list [dict get $s them user] [dict get $s them device] $content]] \
                [mymethod SasToDeviceSent [dict get $e key] $etype]
            return
        }
        set chat [dict get $e chat]
        set oid [tacky::clock microseconds]
        $self Enqueue $chat [dict create kind event oid $oid type $etype content $content \
            sas [dict get $e key]]
    }

    # FAILED the {mxid dev} our to-device verification event did not go to.
    method SasToDeviceSent {key etype failed} {
        if {![llength $failed] || $etype eq "m.key.verification.cancel"} return
        $self SasUnsent $key "no address for [lindex $failed 0]"
    }

    method SasFind {mxid txn} {
        dict for {key e} $Sas {
            if {[dict get $e s txn] eq $txn && [dict get $e mxid] eq $mxid} { return $key }
        }
        return ""
    }

    # Whether an incoming verification request of SENDER's under TXN is
    # taken: from ourselves, a user we share a room with or a contact, under a txn no
    # other verification here has (B21: it replaced that one), and while
    # SENDER has fewer than SAS_OPEN_USER open ones and all users fewer
    # than SAS_OPEN_MAX (AUDIT-B B17: a stranger's requests in a loop were
    # kept for ever, each taking the user's verification sheet over).
    method SasAdmit {sender txn} {
        if {[dict exists $Sas $txn]} { return 0 }
        if {![$self Fellow $sender]} {
            jlog debug "matrix: a verification request from $sender, no contact sharing a room with us, ignored"
            return 0
        }
        set mine 0
        set all 0
        dict for {k e} $Sas {
            if {[dict get $e s stage] in {done cancelled}} continue
            incr all
            if {[dict get $e mxid] eq $sender} { incr mine }
        }
        if {$mine >= $::tacky::xmpp::client::matrix::SAS_OPEN_USER
                || $all >= $::tacky::xmpp::client::matrix::SAS_OPEN_MAX} {
            jlog inform "matrix: a verification request from $sender ignored: too many open"
            return 0
        }
        return 1
    }

    # Whether MXID is a contact: a roster item on a Matrix gateway whose
    # JID is MXID's.
    method InRoster {mxid} {
        if {$mxid eq ""} { return 0 }
        if {[catch {$client roster get} items]} { return 0 }
        foreach it $items {
            set j [dict getdef $it jid ""]
            if {$j ne "" && [$self IsMatrix $j] && [$self PeerMxid $j] eq $mxid} { return 1 }
            # A contact between XMPP accounts, by the user id of its JID.
            if {$j ne "" && ![catch {jid norm [jid bare $j]} b] && ![$self IsMatrix $b]
                    && [$self MxidOfJid $b] eq $mxid} { return 1 }
        }
        return 0
    }

    # A to-device verification event.
    method SasToDevice {etype sender content} {
        set txn [::tacky::xmpp::matrix::jval $content transaction_id]
        if {$txn eq ""} return
        set now [tacky::clock milliseconds]
        if {$etype eq "m.key.verification.request"} {
            if {[::tacky::xmpp::matrix::sas stale $content $now]} {
                jlog inform "matrix: a verification request from $sender too old or too far ahead (its timestamp), ignored"
                return
            }
            if {[$self SasFind $sender $txn] ne "" || ![$self SasAdmit $sender $txn]} return
            set dev [::tacky::xmpp::matrix::jval $content from_device]
            set s [::tacky::xmpp::matrix::sas new responder to_device $txn \
                [dict create user [$self OwnMxid] device [$self OwnDevice]] \
                [dict create user $sender device $dev] $now]
            dict set Sas $txn [dict create key $txn s $s mxid $sender chat "" applied 0]
            if {![$self Has device/$sender/$dev]} { $self Query [list $sender] [myproc Ignore] }
            $self EmitSas $txn
            return
        }
        set key [$self SasFind $sender $txn]
        if {$key eq ""} return
        $self SasStep $key [::tacky::xmpp::matrix::sas receive [dict get $Sas $key s] $etype $content $now]
    }

    # An in-room verification event (in a DM: §3.4).
    method SasRoom {chat room f etype content} {
        set sender [dict get $f sender]
        if {$sender eq ""} return
        # Between XMPP accounts every event names its stanza (megolm-0 §6),
        # a field added under the verification's own content: the start
        # that both sides hash for the commitment is the content without
        # it (megolm-0 §8.1).
        if {[dict getdef $f native 0]} {
            set content [::tacky::xmpp::matrix::jdel $content net.process-one.xmpp-id]
        }
        if {$sender eq [$self OwnMxid]} {
            $self SasOwnRoomEvent $etype $content
            return
        }
        set now [tacky::clock milliseconds]
        if {$etype eq "m.room.message"} {
            if {[::tacky::xmpp::matrix::jval $content to] ne [$self OwnMxid]} return
            set txn [dict get $f id]
            if {$txn eq "" || [$self SasFind $sender $txn] ne "" || ![$self SasAdmit $sender $txn]} return
            set s [::tacky::xmpp::matrix::sas new responder room $txn \
                [dict create user [$self OwnMxid] device [$self OwnDevice]] \
                [dict create user $sender device [::tacky::xmpp::matrix::jval $content from_device]] $now]
            dict set Sas $txn [dict create key $txn s $s mxid $sender chat $chat applied 0]
            $self EmitSas $txn
            return
        }
        set txn [::tacky::xmpp::matrix::jval $content m.relates_to event_id]
        set key [$self SasFind $sender $txn]
        if {$key eq ""} return
        $self SasStep $key [::tacky::xmpp::matrix::sas receive [dict get $Sas $key s] $etype $content $now]
    }

    # An in-room verification event of our own account, from another of
    # our devices (every device of the account reads the chat, and each
    # took the request in): the request it answered (ready, start) or
    # ended (cancel, done) is over on this device, which never answered
    # it -- told as cancelled m.accepted or with the cancel's code, nothing
    # sent (the spec's "accepted elsewhere"). Until 1.3.1 the other
    # devices kept showing the request, and took the requester's start as
    # theirs.
    method SasOwnRoomEvent {etype content} {
        if {$etype ni {m.key.verification.ready m.key.verification.start
                m.key.verification.cancel m.key.verification.done}} return
        set dev [::tacky::xmpp::matrix::jval $content from_device]
        if {$dev ne "" && $dev eq [$self OwnDevice]} return
        set txn [::tacky::xmpp::matrix::jval $content m.relates_to event_id]
        if {$txn eq ""} return
        dict for {key e} $Sas {
            set s [dict get $e s]
            if {[dict get $s txn] ne $txn || [dict get $s role] ne "responder"
                    || [dict get $s stage] ne "requested"} continue
            if {$etype eq "m.key.verification.cancel"} {
                set code [::tacky::xmpp::matrix::jval $content code]
                if {$code eq ""} { set code m.user }
                set r [::tacky::xmpp::matrix::sas elsewhere $s $code \
                    [::tacky::xmpp::matrix::jval $content reason]]
            } else {
                set r [::tacky::xmpp::matrix::sas elsewhere $s m.accepted "answered on another device"]
            }
            $self SasStep $key $r
        }
    }

    # A verification event of ours that could not go (no chat to carry it,
    # no address for the peer): the verification ends here, cancelled with
    # why, so neither the host nor the user waits for an answer that the
    # peer was never asked for. Nothing more is sent.
    method SasUnsent {key why} {
        if {![dict exists $Sas $key]} return
        set s [dict get $Sas $key s]
        if {[dict get $s stage] in {done cancelled}} return
        jlog inform "matrix: a verification event for [dict get $Sas $key mxid] could not be sent: $why"
        dict set s stage cancelled
        dict set s code m.user
        dict set s reason "not sent: $why"
        dict set s by us
        $self SasStep $key [dict create state $s out {}]
    }

    # A verification done: what its MACs proved, trusted.
    method SasApply {key} {
        set e [dict get $Sas $key]
        set s [dict get $e s]
        set mxid [dict get $e mxid]
        set dev [dict get $s them device]
        set ops {}
        set user [$self Get user/$mxid]
        set masterOk 0
        set macd [dict getdef $s their_keys {}]
        set told {}
        foreach kid [dict get $s verified] {
            set id [string range $kid 8 end]
            if {$id eq $dev} {
                set d [$self Get device/$mxid/$dev]
                # The key the MACs proved, not whatever the row holds now: a
                # key changed under the device id meanwhile stays blocked
                # (AUDIT-B B12).
                if {$d ne "" && [dict get $d ed25519] ne [dict getdef $macd $kid ""]} {
                    jlog inform "matrix: $mxid $dev changed its key during the verification; not verified"
                    set d ""
                }
                if {$d ne ""} {
                    if {[dict get $d trust] ne "verified"} { lappend told $dev }
                    dict set d trust verified
                    dict set d verified_by sas
                    dict set d attention 0
                    lappend ops [$self PutOp device/$mxid/$dev $d]
                }
            } elseif {$id eq [dict getdef $user master ""] && [dict getdef $macd $kid ""] eq $id} {
                set masterOk 1
            }
        }
        if {$masterOk} {
            dict set user verified 1
            lappend ops [$self PutOp user/$mxid $user]
            foreach {d rec} [$self DevicesOf $mxid] {
                if {[dict get $rec signed_by_ssk] && [dict get $rec trust] ne "blocked"} {
                    if {[dict get $rec trust] ne "verified" && $d ni $told} { lappend told $d }
                    dict set rec trust verified
                    dict set rec verified_by master
                    lappend ops [$self PutOp device/$mxid/$d $rec]
                }
            }
            set xs [$self Get xsign]
            set rec [dict create master [dict get $user master] signed "" ts [tacky::clock microseconds]]
            if {$xs ne "" && [dict getdef $user master_json ""] ne ""} {
                catch {
                    dict set rec signed [::tacky::xmpp::matrix::jtext [::tacky::xmpp::matrix::sign_master \
                        $xs [$self OwnMxid] [::tacky::xmpp::matrix::jparse [dict get $user master_json]]]]
                }
            }
            lappend ops [$self PutOp xsign_verified/$mxid $rec]
        }
        $store commit $ops
        if {$masterOk} { $self VerifiedChanged $mxid }
        foreach d $told { $client emit matrix <DeviceTrust> -mxid $mxid -device $d -trust verified }
        # A bound OMEMO device is verified with it (megolm-0 §8.3).
        $self BindingsOf $mxid
        foreach room [$self RoomsOf $mxid] {
            set jid [dict getdef [$self Get room/$room] jid ""]
            if {$jid eq ""} continue
            $client emit matrix <Members> -jid $jid
            $self EmitState $jid
        }
    }

    # =====================================================================
    # Cross-signing (§3.5): the seeds synced sealed among our devices
    # =====================================================================

    method XsignPublic {} {
        set xs [$self Get xsign]
        if {$xs eq ""} { return {} }
        ::tacky::xmpp::matrix::xsign_keys $xs
    }

    # Once our own keys are known and the secrets list read: the seeds made
    # when the account has none anywhere, the signing keys uploaded when the
    # gateway's are not ours, this device's keys signed. Known means the
    # gateway answered: a list read that lands while the query is out would
    # otherwise find no master key and make a second one.
    method MaybeBootstrap {} {
        if {$Acc eq "" || [$self OwnDevice] eq "" || $OwnQueried != 2} return
        set me [$self OwnMxid]
        set gwMaster [dict getdef [$self Get user/$me] master ""]
        set xs [$self Get xsign]

        if {$xs eq ""} {
            # What the account's other devices sealed for this one is in
            # (or its read failed: nothing is known, and nothing is done).
            if {![$self SecretsSettled]} {
                if {[$self OldSeedsShut] && !$XsignLost && $XsignTimer eq ""} {
                    set XsignTimer [tacky::clock after $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS [mymethod XsignWaited]]
                }
                return
            }
            if {$gwMaster ne ""} {
                # The account is cross-signed and the seeds are not here:
                # they come sealed from another device of ours, if one has
                # them and is told to trust this one. Never made anew here
                # unasked (reset_cross_signing is the user's word).
                if {!$XsignLost && $XsignTimer eq ""} {
                    set XsignTimer [tacky::clock after $::tacky::xmpp::client::matrix::XSIGN_WAIT_MS [mymethod XsignWaited]]
                }
                $self XsignTell
                return
            }
            # The account's seeds may be in an entry this device cannot
            # open yet (sealed before it was verified, or by a device not
            # verified here): none are made over them. A re-read once our
            # devices' trust changes settles the tier again.
            if {![$self SecretsWereRead]} return
            set xs [::tacky::xmpp::matrix::xsign_new]
            dict set xs ts [tacky::clock microseconds]
            $self Put xsign $xs
            $self SecretsChanged
        }
        $self XsignHere
        set mine [dict get [$self XsignPublic] master]
        if {$gwMaster ne $mine} {
            $self UploadSigning
            return
        }
        set d [$self Get device/$me/[$self OwnDevice]]
        if {$d eq "" || ![dict get $d signed_by_ssk]} {
            $self PublishDevice
        } else {
            $client emit matrix <OwnKeysReady>
        }
        $self XsignTell
    }

    method OnOwnSigned {ok} {
        set d [$self Get device/[$self OwnMxid]/[$self OwnDevice]]
        if {$d ne "" && [dict get $d signed_by_ssk]} { $client emit matrix <OwnKeysReady> }
        $self XsignTell
    }

    # The wait for the seeds ran out.
    method XsignWaited {} {
        set XsignTimer ""
        if {[$self Get xsign] ne ""} return
        set XsignLost 1
        jlog inform "matrix: the account's cross-signing seeds did not come from another device: unavailable until they do or the user resets them"
        $self XsignTell
    }
    # The seeds are here (made, synced or reset).
    method XsignHere {} {
        if {$XsignTimer ne ""} { tacky::clock after cancel $XsignTimer; set XsignTimer "" }
        set XsignLost 0
    }
    # own_keys' cross_signing: `ready` (the keys here, this device signed),
    # `unavailable` (the account has keys, the seeds did not come in
    # XSIGN_WAIT_MS), else `waiting`.
    method XsignState {} {
        set own [$self Get device/[$self OwnMxid]/[$self OwnDevice]]
        if {[llength [$self XsignPublic]] && $own ne "" && [dict get $own signed_by_ssk]} { return ready }
        if {$XsignLost && [$self Get xsign] eq ""} { return unavailable }
        return waiting
    }
    method XsignTell {} {
        set st [$self XsignState]
        if {$st eq $XsignTold} return
        set XsignTold $st
        $client emit matrix <CrossSigning> -state $st
    }

    method UploadSigning {} {
        # megolm-0 §2.2: the public halves in our node, and this device's
        # keys again with the self-signing key's signature.
        $self PublishSigning
        $self PublishDevice
    }

    # The seeds in the sync store (secret tier, key matrix-secrets): JSON
    # {"master","self","user","backup"}, the three seeds' base64 and the
    # key backup's private key or its word that the user turned it off
    # (matrixbackup.tcl's <backup/> as XML text, left out when there is
    # none), stamped with the newer of the seeds' and the backup's own
    # stamps. A tombstone is never taken: the seeds are the account's
    # Matrix identity, and nothing of ours deletes them.
    method SecretsTs {} {
        expr {max([dict getdef [$self Get xsign] ts 0], [$Backup SealedTs])}
    }

    # The seeds', the backup's and each verified user's stamp kept too far
    # ahead (before 1.4.0 bounded stamps) lowered to 1 and saved (pte_seal
    # healed), so a real newer store entry is taken; nothing is published
    # for it. At the start, and before the move (Reconcile).
    method HealStamps {} {
        set ops {}
        set xs [$self Get xsign]
        if {$xs ne "" && ![catch {dict size $xs}] && [string is entier -strict [dict getdef $xs ts 0]]
                && [::xmpp::client::pte_seal::healed [dict get $xs ts]] != [dict get $xs ts]} {
            lappend ops [$self PutOp xsign [dict replace $xs ts 1]]
        }
        foreach k [$self Keys xsign_verified/*] {
            set rec [$self Get $k]
            if {[catch {dict getdef $rec ts 0} ts]} continue
            if {[string is entier -strict $ts] && [::xmpp::client::pte_seal::healed $ts] != $ts} {
                lappend ops [$self PutOp $k [dict replace $rec ts 1]]
            }
        }
        if {[llength $ops]} { catch {$store commit $ops} }
        set bts [$Backup SealedTs]
        if {[string is entier -strict $bts] && [::xmpp::client::pte_seal::healed $bts] != $bts} {
            catch {$Backup SetB ts 1}
        }
    }
    method SecretsValue {} {
        set xs [$self Get xsign]
        if {$xs eq ""} { return [list 0 ""] }
        set v [list master [dict get $xs master] self [dict get $xs self] user [dict get $xs user]]
        set backup [$Backup SealedNode]
        if {$backup ne ""} { lappend v backup [::tacky::core::xml::write $backup] }
        list [$self SecretsTs] [JsonObject $v]
    }
    # A local change of the seeds or the backup's key mirrored into the
    # store; one it cannot take stays here (logged), and goes in at the
    # next session's settling (Reconcile).
    method SecretsChanged {} {
        lassign [$self SecretsValue] ts json
        if {!$ts || [catch {$client sync tier secret} T]} return
        if {[catch {$T own_set matrix-secrets $json $ts} err]} {
            jlog inform "matrix: the cross-signing keys were not synced: $err"
        }
    }
    method OnSecretsEntry {key entry remote} {
        if {$remote && $key eq "matrix-secrets"} { $self TakeSecretsEntry $entry }
    }
    # The store's entry, when newer than the seeds here: taken as a newer
    # 1.3.10 list was.
    method TakeSecretsEntry {entry} {
        if {$entry eq ""} return
        if {[dict get $entry del]} {
            jlog inform "matrix: a deletion of the cross-signing keys in the sync store ignored; the keys here are kept"
            return
        }
        set ts [dict get $entry ts]
        if {$ts <= [$self SecretsTs]} return
        if {[catch {
            set v [::tacky::xmpp::matrix::jparse [dict get $entry value]]
            set xs [dict create ts $ts]
            foreach k {master self user} {
                set s [::tacky::xmpp::matrix::jval $v $k]
                if {[catch {binary decode base64 -strict $s} b] || [string length $b] != 32} { error "a bad seed" }
                dict set xs $k $s
            }
            set backup ""
            set bx [::tacky::xmpp::matrix::jval $v backup]
            if {$bx ne ""} { set backup [::tacky::core::xml::parse $bx] }
        } err]} {
            jlog inform "matrix: the cross-signing keys in the sync store were not read: $err"
            return
        }
        $self TakeSeeds $ts $xs $backup
    }
    method TakeSeeds {ts xs backup} {
        $self Put xsign $xs
        $Backup TakeSealed $ts $backup
        $self Later MaybeBootstrap
    }
    # The 1.3.10 list's item (legacy, read once to move it in).
    method ApplySecrets {ts xml from} {
        set n [::tacky::core::xml::parse $xml]
        if {[dict get $n tag] ne "secrets" || [dict getdef $n ns ""] ne $::tacky::xmpp::client::matrix::NS_SECRETS} {
            error "no Matrix secrets"
        }
        set xs [dict create ts $ts]
        foreach k {master self user} {
            set v [xsearch $n -get @$k]
            if {[catch {binary decode base64 -strict $v} b] || [string length $b] != 32} { error "a bad seed" }
            dict set xs $k $v
        }
        $self TakeSeeds $ts $xs [xsearch $n backup -get node]
        return 0
    }

    # The secret tier read this session, and the seeds' old list moved in:
    # whatever the account's other devices put there for this one is here,
    # unless it cannot be opened here (SecretsWereRead). Not after a read
    # that failed: nothing is known then.
    method SecretsSettled {} {
        if {[catch {$client sync tier secret} T]} { return 0 }
        expr {[$T ready] && ![$T failed] && [$self MovedAlready matrix-secrets]}
    }
    # ... and no entry there this device cannot open could hold the seeds
    # (the key backup's key, its word "off"): what makes new ones, or a
    # new backup, waits for this.
    method SecretsWereRead {} {
        expr {[$self SecretsSettled] && ![[$client sync tier secret] blocked matrix-secrets]}
    }

    # The users we verified in the store (verified tier, one key
    # matrix-verified/<mxid> each): JSON {"master","signed"}, signed (our
    # self-signing of their master key, canonical JSON) left out when
    # there is none, stamped with the verification's own stamp. Merged per
    # user, the newer stamp winning as the 1.3.10 list was.
    method VerifiedTs {} {
        set ts 0
        foreach k [$self Keys xsign_verified/*] {
            set v [dict getdef [$self Get $k] ts 0]
            if {$v > $ts} { set ts $v }
        }
        return $ts
    }
    method VerifiedValue {rec} {
        set v [list master [dict get $rec master]]
        if {[dict getdef $rec signed ""] ne ""} { lappend v signed [dict get $rec signed] }
        JsonObject $v
    }
    method VerifiedChanged {mxid} {
        set rec [$self Get xsign_verified/$mxid]
        if {$rec eq "" || [catch {$client sync tier verified} T]} return
        if {[catch {$T own_set matrix-verified/$mxid [$self VerifiedValue $rec] [dict get $rec ts]} err]} {
            jlog inform "matrix: the verification of $mxid was not synced: $err"
        }
    }
    method OnVerifiedEntry {key entry remote} {
        if {$remote} { $self TakeVerifiedEntries [list $key $entry] }
    }
    # Store entries {KEY ENTRY ...} into the users we verified.
    method TakeVerifiedEntries {entries} {
        set recs {}
        foreach {key entry} $entries {
            set mxid [string range $key 16 end]
            if {$mxid eq ""} continue
            if {[dict get $entry del]} {
                dict set recs $mxid [dict create del 1 ts [dict get $entry ts]]
                continue
            }
            if {[catch {
                set v [::tacky::xmpp::matrix::jparse [dict get $entry value]]
                set master [::tacky::xmpp::matrix::jval $v master]
                if {$master eq ""} { error "no master key" }
                dict set recs $mxid [dict create master $master \
                    signed [::tacky::xmpp::matrix::jval $v signed] ts [dict get $entry ts]]
            } err]} {
                jlog inform "matrix: the verification of $mxid in the sync store was not read: $err"
            }
        }
        $self TakeVerified $recs
    }
    # mxid -> {master signed ts} (or {del 1 ts}) applied where newer than
    # the one here: a verification verifies the user and every device of
    # theirs that chains to the master key, as SasApply on the device that
    # verified; a deletion drops the record (the user's trust stays).
    method TakeVerified {recs} {
        set ops {}
        set changed {}
        dict for {mxid rec} $recs {
            set mine [$self Get xsign_verified/$mxid]
            if {$mine ne "" && [dict get $mine ts] >= [dict get $rec ts]} continue
            if {[dict getdef $rec del 0]} {
                if {$mine ne ""} { lappend ops [$self DelOp xsign_verified/$mxid] }
                continue
            }
            lappend ops [$self PutOp xsign_verified/$mxid $rec]
            set user [$self Get user/$mxid]
            if {$user ne "" && [dict getdef $user master ""] eq [dict get $rec master]} {
                dict set user verified 1
                lappend ops [$self PutOp user/$mxid $user]
                foreach {d drec} [$self DevicesOf $mxid] {
                    if {[dict get $drec signed_by_ssk] && [dict get $drec trust] ne "blocked"} {
                        dict set drec trust verified
                        dict set drec verified_by master
                        lappend ops [$self PutOp device/$mxid/$d $drec]
                    }
                }
                lappend changed $mxid
            }
        }
        if {![llength $ops]} return
        $store commit $ops
        foreach mxid [lsort -unique $changed] {
            foreach room [$self RoomsOf $mxid] {
                $client emit matrix <Members> -jid [dict get [$self Get room/$room] jid]
                $self EmitState [dict get [$self Get room/$room] jid]
            }
        }
    }
    # The 1.3.10 list's item (legacy, read once to move it in).
    method ApplyVerified {ts xml from} {
        set n [::tacky::core::xml::parse $xml]
        if {[dict get $n tag] ne "verified" || [dict getdef $n ns ""] ne $::tacky::xmpp::client::matrix::NS_VERIFIED} {
            error "no verified Matrix users"
        }
        set recs {}
        xsearch $n user -script u {
            set rec [dict create master [xsearch $u -get @master] signed [xsearch $u -get body] \
                ts [xsearch $u -get @ts]]
            if {![string is wide -strict [dict get $rec ts]]} continue
            dict set recs [xsearch $u -get @id] $rec
        }
        $self TakeVerified $recs
        return 0
    }

    # ---- the move into the sync store (docs/protocol/sync-0.md 7.5) ---------

    # Compact JSON of string members in the order given (a sync store
    # value: a fixed member order, no whitespace).
    proc JsonObject {pairs} {
        set parts {}
        foreach {k v} $pairs {
            lappend parts "[::tacky::xmpp::matrix::jtext [list s $k]]:[::tacky::xmpp::matrix::jtext [list s $v]]"
        }
        return "\{[join $parts ,]\}"
    }

    proc ListOf {what} {
        dict get {secrets {matrix-secrets secret} verified {matrix-verified verified}} $what
    }
    method MovedAlready {type} {
        expr {![catch {$client sync moved $type} m] && $m}
    }

    # A tier settled (a session's read in, a re-read, a resume).
    method OnSyncSettled {args} {
        switch -- [dict getdef $args -tier ""] {
            secret {
                $self MoveOrSync secrets
                $self Later MaybeBootstrap
            }
            verified { $self MoveOrSync verified }
        }
    }

    # Once the tier is read: a list moved already is put in step (each
    # element here at its own stamp, the store's newer ones taken); else,
    # once Matrix is in use here (InUse; an account that never used it asks
    # nothing more than the tier's read), its old node is read once when
    # this device held the list or no device of the account moved it, and
    # the list moved in (MoveIn).
    method MoveOrSync {what} {
        lassign [ListOf $what] type tier
        if {[catch {$client sync tier $tier} T] || ![$T ready]} return
        if {[$self MovedAlready $type]} {
            $self Reconcile $what
            return
        }
        if {![$self InUse] || [dict exists $OldAsked $what]} return
        set list [expr {$what eq "secrets" ? $SecretsList : $VerifiedList}]
        set held [expr {$what eq "secrets" ? [$self SecretsTs] > 0 : [llength [$self Keys xsign_verified/*]] > 0}]
        if {$list eq "" || [dict get [$T status] state] eq "local"
                || (!$held && [$client sync was_moved $tier $type])} {
            # No old node to read here (no identity to open it), or one a
            # device of the account left behind already.
            $self MoveIn $what
            return
        }
        dict set OldAsked $what 1
        dict unset OldOk $what
        catch {$client pte_seal want $type}
    }

    # The legacy list's read answered: -ahead is asked only of one that was
    # not an error (an empty node, an item applied, refused or not openable
    # here: all read under the 1.3.10 rules).
    method OldRead {what nodeTs} {
        dict set OldOk $what 1
        return 0
    }
    method OldSettled {what} {
        if {![dict exists $OldOk $what]} {
            jlog inform "matrix: the old [lindex [ListOf $what] 0] list was not read; moved at the next session"
            return
        }
        # Seeds are there this device cannot open, and it has none: not
        # moved, so none are made over them (SecretsSettled). The node is
        # read again when our devices' trust changes and at each session,
        # until it opens, another device moved it, or the user resets.
        if {$what eq "secrets" && [$self Get xsign] eq "" && [$self OldSeedsShut]} {
            jlog inform "matrix: the account's cross-signing keys are on its old node and cannot be read here yet; none are made"
            $self Later MaybeBootstrap
            return
        }
        $self MoveIn $what
    }
    method OldSeedsShut {} {
        expr {![catch {$client sync OldWasRead matrix-secrets} r] && $r eq "0"}
    }

    # The list moved: each element at its own stamp, the store's newer
    # entries taken here, the tier marked, the old node retired (never
    # read, published or advertised again; deleted by sync.tcl
    # OldRun).
    method MoveIn {what} {
        lassign [ListOf $what] type tier
        if {[$self MovedAlready $type]} return
        $self Reconcile $what
        if {[catch {$client sync mark_moved $tier $type} err]} {
            jlog inform "matrix: the $type list was not marked moved (tried again next session): $err"
            return
        }
        catch {$client pte_seal retire $type}
        if {$what eq "secrets"} {
            set SecretsList ""
            $self Later MaybeBootstrap
        } else {
            set VerifiedList ""
        }
    }

    # The list here into the store at its stamps (puts only), then the
    # store's newer entries here.
    method Reconcile {what} {
        $self HealStamps
        if {$what eq "secrets"} {
            $self SecretsChanged
            if {![catch {$client sync tier secret} T]} { $self TakeSecretsEntry [$T own_get matrix-secrets] }
            return
        }
        foreach k [$self Keys xsign_verified/*] { $self VerifiedChanged [string range $k 15 end] }
        if {![catch {$client sync tier verified} T]} {
            $self TakeVerifiedEntries [$T own_list matrix-verified/ -deleted 1]
        }
    }

    # =====================================================================
    # The chat list and the state of a chat
    # =====================================================================

    # The room row of CHAT, "" when none is known.
    method RoomOf {chat} {
        set room [dict getdef $JidRoom [Bare $chat] ""]
        if {$room eq ""} { return "" }
        return $room
    }

    # ChatEntry.matrix: {encrypted trust} on a Matrix chat, "" on any other.
    method entryOf {chat} {
        if {![$self Enabled]} { return "" }
        set gw [$self IsMatrix $chat]
        if {!$gw && ![$self IsMegolm $chat]} { return "" }
        set room [$self RoomOf $chat]
        set enc [expr {$room ne "" && [dict getdef [$self Get room/$room] encrypted 0]}]
        dict create encrypted $enc trust [if {$enc} {$self ChatTrust $room} else {string cat none}] gateway $gw
    }

    # The members' devices in one word (MatrixChatTrust).
    # (Kept a room, until a device comes, goes or changes its trust: the
    # chat list asks at each of its lines.)
    method ChatTrust {room} {
        set members [dict getdef [$self Get room/$room] members {}]
        lassign [dict getdef $Trusts $room {}] serial of trust
        if {$serial eq $TrustSerial && $of eq $members} { return $trust }
        set trust [$self ReckonTrust $room]
        dict set Trusts $room [list $TrustSerial $members $trust]
        return $trust
    }
    # room id -> {TrustSerial members ChatTrust's word}; TrustSerial counts
    # the changes of whose devices there are and how they are trusted.
    variable Trusts {}
    variable TrustSerial 0
    method ReckonTrust {room} {
        set v 0
        set u 0
        set me [$self OwnMxid]
        foreach m [Members [$self Get room/$room]] {
            foreach {dev d} [$self DevicesOf $m] {
                if {$m eq $me && $dev eq [$self OwnDevice]} continue
                if {$m eq $me} continue
                if {[dict get $d trust] eq "verified"} { incr v } else { incr u }
            }
        }
        if {$v && !$u} { return verified }
        if {$v} { return mixed }
        return unverified
    }

    # Devices waiting for the user: a changed key, and a device not
    # verified of a user the user verified (it gets no room key, PlanSession).
    method Attention {room} {
        set n 0
        set me [$self OwnMxid]
        foreach m [Members [$self Get room/$room]] {
            set devs [$self DevicesOf $m]
            set strict [$self UserVerified $m $devs]
            foreach {dev d} $devs {
                if {$m eq $me && $dev eq [$self OwnDevice]} continue
                if {[dict get $d trust] eq "blocked" && [dict get $d verified_by] eq ""} { incr n }
                if {$strict && [dict get $d trust] eq "unverified"} { incr n }
            }
        }
        return $n
    }

    # 1 when the user verified MXID: its master key, or any device of it (a
    # SAS, a chain, a bound OMEMO device, by hand). Our own user by another
    # device of ours verified alone: holding our own seeds is no decision of
    # the user's, as OMEMO's own devices stay trusted blind until the user
    # verifies one of them (omemo Usable). DEVS: DevicesOf's list, by a
    # caller that has it.
    method UserVerified {mxid {devs none}} {
        set me [$self OwnMxid]
        if {$mxid ne $me && [dict getdef [$self Get user/$mxid] verified 0]} { return 1 }
        if {$devs eq "none"} { set devs [$self DevicesOf $mxid] }
        foreach {dev d} $devs {
            if {[dict get $d trust] ne "verified"} continue
            if {$mxid eq $me && $dev eq [$self OwnDevice]} continue
            return 1
        }
        return 0
    }

    method EmitState {jid} {
        set room [$self RoomOf $jid]
        set r [expr {$room eq "" ? "" : [$self Get room/$room]}]
        set enc [expr {$r ne "" && [dict getdef $r encrypted 0]}]
        $client emit matrix <State> -jid $jid -encrypted $enc \
            -attention [expr {$room eq "" ? 0 : [$self Attention $room]}]
        set chat [if {$r ne "" && ![dict getdef $r direct 1]} {string cat "$jid?join"} else {string cat $jid}]
        catch {$client chatlist EmitEntry $chat}
    }

    method DeviceView {mxid dev d} {
        set b [$self BindingOf $mxid $dev]
        set d [$self Get device/$mxid/$dev]
        dict create mxid $mxid device_id $dev name [dict getdef $d name ""] \
            ed25519 [dict get $d ed25519] curve25519 [dict get $d curve25519] \
            trust [dict get $d trust] signed_by_ssk [dict get $d signed_by_ssk] \
            first_seen [dict getdef $d first_seen 0] last_used [dict getdef $d last_used 0] \
            omemo_device [dict get $b omemo_device] bound [dict get $b bound] gone 0
    }

    method MemberView {mxid} {
        set devs {}
        foreach {dev d} [$self DevicesOf $mxid] { lappend devs [$self DeviceView $mxid $dev $d] }
        dict create mxid $mxid name "" verified [dict getdef [$self Get user/$mxid] verified 0] devices $devs \
            jid [$self JidOf $mxid]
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

    # ---- who is who ---------------------------------------------------------

    # 1 for a chat through a Matrix gateway (IsMatrix), by its domain.
    method IsGateway {chat} { $self IsMatrix $chat }

    # The user id of a bare JID: a Matrix user's behind a gateway of ours
    # (u%srv@G), else the one the JID fixes (megolm-0 §1.1); "" for none, any
    # other JID at the gateway (a room's, a second spelling of a user's) too.
    method MxidOfJid {bare} {
        if {[$self IsMatrix $bare]} { return [JidMxid $bare] }
        if {[$self AtFormerGateway $bare]} { return "" }
        ::tacky::xmpp::megolm::user_id $bare
    }

    # The bare JID a user id is reached at, as this device met it ("" when
    # it never did): the user id of that JID is checked to be MXID, so the
    # row can only say what MxidOfJid says.
    method JidOf {mxid} {
        set j [$self Get jid/$mxid]
        if {$j ne "" || $mxid eq ""} { return $j }
        # An account of our own server, met only as a member of a Matrix
        # room: its keys are in its own node, and the gateway serves other
        # homeservers' users alone (megolm-0 §10).
        set me [$self OwnMxid]
        if {$me ne "" && [string range $mxid [string first : $mxid] end] eq [string range $me [string first : $me] end]} {
            return [::tacky::xmpp::megolm::user_jid $mxid]
        }
        # A Matrix user never met at a JID is at the account's gateway
        # (megolm-0 §1.1), when it has one.
        set gw ""
        catch {set gw [$self OwnGateway]}
        set j [::tacky::xmpp::megolm::gateway_jid $mxid $gw]
        if {$j eq "" || [$self MxidOfJid $j] ne $mxid} { return "" }
        return $j
    }

    method NoteJid {mxid bare} {
        if {$mxid eq "" || $bare eq "" || [$self MxidOfJid $bare] ne $mxid} { return 0 }
        if {[$self Get jid/$mxid] ne $bare} { $self Put jid/$mxid $bare }
        return 1
    }

    # 1 for a user whose keys are in PEP and whose to-device is a message:
    # one met at a JID that is no gateway's.
    method IsNativeUser {mxid} {
        set j [$self Get jid/$mxid]
        expr {$j ne "" && ![$self IsMatrix $j]}
    }

    # ---- this device ----------------------------------------------------------

    # The Olm account and the ids megolm-0 §1 computes, made or corrected;
    # 0 when the account's JID has no user id (nothing of Megolm then).
    method EnsureDevice {} {
        set full [$client cget -jid]
        set bare [$client bare]
        set me [::tacky::xmpp::megolm::user_id $bare]
        if {$me eq "" || [jid resource $full] eq ""} { return 0 }
        set ops {}
        if {$Acc eq ""} {
            set Acc [::tacky::olm account new]
            lappend ops [$self AccountOp]
        }
        set ed [dict get [::tacky::olm account identity $Acc] ed25519]
        set dev [::tacky::xmpp::megolm::device_id $bare [jid resource $full] $ed]
        set a [$self Get account]
        set old [dict getdef $a device_id ""]
        if {$old ne $dev || [dict getdef $a mxid ""] ne $me} {
            # A first run, or a resource the server made us change: the id
            # is the computed one, the keys and every session stay. (A
            # matrix-e2e/0 device's rows were deleted, cleanup.tcl.)
            if {$old ne ""} {
                dict set a retired [lrange [linsert [dict getdef $a retired {}] 0 $old] 0 4]
                dict set a pep_retract $old
                if {[$self Has device/$me/$old]} { lappend ops [$self DelOp device/$me/$old] }
            }
            foreach {k v} [list device_id $dev mxid $me pep_hash "" uploaded 0 registered 0] {
                dict set a $k $v
            }
            foreach k {gw replaces fb_prev_at} { if {![dict exists $a $k]} { dict set a $k [expr {$k eq "fb_prev_at" ? 0 : ""}] } }
            lappend ops [$self PutOp account $a]
            if {![$self Has seq]} { lappend ops [$self PutOp seq 0] }
            jlog inform "matrix: this device is $dev of $me[expr {$old ne "" ? " (was $old)" : ""}]"
        }
        if {[llength $ops]} { $store commit $ops }
        $self NoteJid $me $bare
        return 1
    }

    # The fallback key as the item carries it: the unpublished one signed
    # (kept as text, since the account says it only until it is published),
    # one made when there is none or the one there is a week old.
    method FallbackText {} {
        set now [tacky::clock milliseconds]
        set a [$self Get account]
        set age [expr {$now - [dict getdef $a fb_at 0]}]
        if {[dict getdef $a fb_json ""] eq "" || $age >= $::tacky::xmpp::client::matrix::FALLBACK_ROTATE_MS} {
            ::tacky::olm account generate_fallback_key $Acc
            set fbk [::tacky::xmpp::matrix::fallback_key_json $Acc [$self OwnMxid] [$self OwnDevice]]
            dict set a fb_json [::tacky::xmpp::matrix::jtext $fbk]
            if {[dict getdef $a fb_at 0] > 0} { dict set a fb_prev_at $now }
            dict set a fb_at $now
            dict set a fallback_published 0
            $self SaveAccount account $a
            # Whoever asked for it, our item has it next.
            $self Later PublishDevice
        }
        dict get $a fb_json
    }

    # Our item of the node (megolm-0 §2.1), published when it is not what
    # the node was last given.
    method PublishDevice {{force 0}} {
        if {!$Live || $Acc eq "" || [$self OwnDevice] eq "" || $Publishing} {
            if {$Publishing} { set PublishAgain 1 }
            return
        }
        set dev [$self OwnDevice]
        set keys [::tacky::xmpp::matrix::jtext [$self DeviceKeys]]
        set fb [$self FallbackText]
        set bind [$self OwnBinding]
        set ns $::tacky::xmpp::client::matrix::NSM
        set payload [j device -ns $ns -id $dev {
            j keys -body $keys
            j fallback -body $fb
            if {$bind ne ""} {
                j omemo -device [dict get $bind device] -sig [dict get $bind sig] -ed-sig [dict get $bind ed_sig]
            }
        }]
        set hash [binary encode hex [::tacky::crypto::digest sha-256 \
            [encoding convertto utf-8 [::tacky::core::xml::write $payload]]]]
        if {!$force && [$self A pep_hash] eq $hash} return
        set Publishing 1
        # notify_retract: a device gone is told to who follows the node,
        # so their sessions rotate at once and not at the next hourly read.
        $client pubsub publishItem $ns [j item -id $dev { j #as-is $payload }] \
            {pubsub#access_model open pubsub#persist_items true pubsub#max_items max
             pubsub#notify_retract true} \
            [mymethod OnDevicePublished $dev $hash]
    }

    method OnDevicePublished {dev hash stanza} {
        set Publishing 0
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog warn "matrix: the device's keys were not published: [ErrorText [$self ErrorOf $stanza]]"
            return
        }
        if {$dev ne [$self OwnDevice]} return
        catch {::tacky::olm account mark_published $Acc}
        set a [$self Get account]
        dict set a pep_hash $hash
        # The one replaced goes a day after its successor is on the node.
        if {![dict getdef $a fallback_published 0] && [dict getdef $a fb_prev_at 0] > 0} {
            dict set a fb_prev_at [tacky::clock milliseconds]
        }
        dict set a fallback_published 1
        set old [dict getdef $a pep_retract ""]
        dict unset a pep_retract
        $self SaveAccount account $a
        if {$old ne "" && $old ne $dev} {
            # The item of the id this device had before (megolm-0 §1.2).
            $client pubsub Retract [$client bare] $::tacky::xmpp::client::matrix::NSM $old true "" ""
        }
        if {$PublishAgain} {
            set PublishAgain 0
            $self PublishDevice
        }
        if {!$OwnQueried} {
            $self QueryOwn
        } elseif {[$self Get xsign] ne ""} {
            $self Query [list [$self OwnMxid]] [mymethod OnOwnSigned]
        }
    }

    # The cross-signing item (megolm-0 §2.2), when the seeds are here.
    method PublishSigning {} {
        set xs [$self Get xsign]
        if {!$Live || $xs eq ""} return
        set pub [::tacky::xmpp::matrix::xsign_public $xs [$self OwnMxid]]
        set ns $::tacky::xmpp::client::matrix::NSM
        set payload [j cross-signing -ns $ns {
            j master -body [::tacky::xmpp::matrix::jtext [dict get $pub master]]
            j self-signing -body [::tacky::xmpp::matrix::jtext [dict get $pub self]]
            j user-signing -body [::tacky::xmpp::matrix::jtext [dict get $pub user]]
        }]
        set hash [binary encode hex [::tacky::crypto::digest sha-256 \
            [encoding convertto utf-8 [::tacky::core::xml::write $payload]]]]
        if {[$self A pep_xsign] eq $hash} return
        $client pubsub publishItem $ns \
            [j item -id $::tacky::xmpp::megolm::ITEM_XSIGN { j #as-is $payload }] \
            {pubsub#access_model open pubsub#persist_items true pubsub#max_items max
             pubsub#notify_retract true} \
            [mymethod OnSigningPublished $hash]
    }

    method OnSigningPublished {hash stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog warn "matrix: the cross-signing keys were not published: [ErrorText [$self ErrorOf $stanza]]"
            return
        }
        $self SetA pep_xsign $hash
    }

    # The session is up: the device made sure of, its item published, the
    # account's lists and our own node read.
    method StartNative {} {
        if {!$Live || ![$self Enabled]} return
        if {![$self EnsureDevice]} return
        $self WantLists
        if {$TickTimer eq ""} { $self ScheduleTick }
        $self PublishDevice
        $self PublishSigning
        if {!$OwnQueried} { $self QueryOwn }
        $self Work
        # Our devices verified while no stream was up, or whose requests
        # were not all answered.
        foreach dev [$self KeyHolders] { if {[llength [$self Keys asked/$dev/*]]} { $self AnswerAsked $dev } }
        $self AskAnew
        $self AskDue
        $self RefileSoon
        # What was written with no stream, in the chats that need no gateway
        # (a gateway's are Start's), and by a process before this one.
        $self KeptGo
        foreach chat [dict keys $SendQ] { if {![$self IsMatrix $chat]} { $self Pump $chat } }
    }

    # The account's old lists (the cross-signing seeds, the users we
    # verified) moved into the sync store once Megolm is in use (InUse).
    method WantLists {} {
        if {!$Live || ![$self InUse]} return
        $self MoveOrSync secrets
        $self MoveOrSync verified
    }

    # ---- a user's node read (megolm-0 §2.3) --------------------------------------

    method QueryNative {mxid cmd} {
        set jid [$self JidOf $mxid]
        if {$jid eq ""} { {*}$cmd 0; return }
        $self Iq get $jid [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::tacky::xmpp::client::matrix::NSM
        }] [mymethod OnNativeItems $mxid $jid $cmd]
    }

    # The node's items as one <keys-query/> answer's <user/>, which
    # TakeUserKeys files: only items that check (megolm::check_device), the
    # cross-signing keys as they are (TakeUserKeys checks them), each
    # device's fallback key and binding kept beside it.
    method OnNativeItems {mxid jid cmd verdict answer} {
        set J ::tacky::xmpp::matrix
        if {$verdict ne "ok"} {
            if {[lindex $answer 0] ne "item-not-found"} {
                jlog inform "matrix: the keys of $jid were not read: [ErrorText $answer]"
                {*}$cmd 0
                return
            }
            set items {}
        } else {
            set items [xsearch $answer pubsub items item]
        }
        set ns $::tacky::xmpp::client::matrix::NSM
        set gwUser [$self IsMatrix $jid]
        set dks [${J}::jobj]
        set obj [${J}::jobj]
        set ops {}
        set seen {}
        foreach item $items {
            set id [xsearch $item -get @id]
            if {$id eq $::tacky::xmpp::megolm::ITEM_XSIGN} {
                set cs [xsearch $item cross-signing -ns $ns -get node]
                if {$cs eq ""} continue
                foreach {tag key} {master master_key self-signing self_signing_key} {
                    set text [string trim [xsearch $cs $tag -get body]]
                    if {$text ne "" && ![catch {${J}::jparse $text} t]} { set obj [${J}::jput $obj $key $t] }
                }
                continue
            }
            set d [xsearch $item device -ns $ns -get node]
            if {$d eq ""} continue
            # (A Matrix user's device ids are whatever its homeserver has;
            # only an XMPP account's are megolm-0 §1.2's.)
            if {[catch {::tacky::xmpp::megolm::check_device $jid $id [xsearch $d -get @id] \
                            [xsearch $d keys -get body] [if {$gwUser} {string cat $mxid}]} dev]} {
                jlog inform "matrix: an item $id of $jid is no device: $dev"
                continue
            }
            set dks [${J}::jput $dks $id [dict get $dev keys]]
            lappend seen $id
            set fb ""
            if {![catch {::tacky::xmpp::megolm::check_fallback $mxid $id [dict get $dev ed25519] \
                             [xsearch $d fallback -get body]} f]} {
                set fb [dict create id [dict get $f id] key [dict get $f key]]
            }
            set bind ""
            set o [xsearch $d omemo -get node]
            if {$o ne ""} {
                set bind [dict create device [xsearch $o -get @device] sig [xsearch $o -get @sig] \
                    ed_sig [xsearch $o -get @ed-sig]]
            }
            set extra [dict create fallback $fb omemo $bind]
            if {[$self Get devx/$mxid/$id] ne $extra} { lappend ops [$self PutOp devx/$mxid/$id $extra] }
        }
        foreach k [$self Keys devx/$mxid/*] {
            if {[lindex [split $k /] end] ni $seen} { lappend ops [$self DelOp $k] }
        }
        if {[llength $ops]} { $store commit $ops }
        set obj [${J}::jput $obj device_keys $dks]
        set u [j user -id $mxid -fresh 1 -native 1 -body [${J}::jtext $obj]]
        if {[catch {$self TakeUserKeys $u [expr {[llength $ops] > 0}]} err]} {
            jlog inform "matrix: the keys of $mxid were not taken: $err"
            {*}$cmd 0
            return
        }
        if {$mxid eq [$self OwnMxid]} { $self OwnNodeRead $seen }
        $self BindingsOf $mxid
        if {[dict getdef $Aside $mxid asked] ne "asked"} { $self AsideOver $mxid }
        {*}$cmd 1
    }

    # Our own node as it is: our item missing from it (a server that lost
    # it, a node made anew) is published again.
    method OwnNodeRead {seen} {
        # A second device, or cross-signing keys, in our node: in use.
        $self WantLists
        if {[$self OwnDevice] ni $seen && [$self A pep_hash] ne ""} {
            $self SetA pep_hash ""
            $self PublishDevice
        }
    }

    # The node's +notify event of an account we know: its keys asked again,
    # the sessions shared with it due to rotate when a device is gone
    # (TakeUserKeys).
    method NotifyFrom {jid} {
        if {[catch {jid norm [jid bare $jid]} b]} { return 0 }
        set m [$self MxidOfJid $b]
        expr {$m ne "" && ($m eq [$self OwnMxid] || [$self JidOf $m] eq $b)}
    }

    method OnNodeEvent {stanza} {
        if {![$self Enabled]} return
        set from [xsearch $stanza -get @from]
        if {$from eq ""} { set from [$client bare] }
        if {[catch {jid norm [jid bare $from]} b]} return
        set m [$self MxidOfJid $b]
        if {$m eq "" || ![$self NotifyFrom $b]} return
        if {[dict exists $NodeDue $m]} return
        dict set NodeDue $m 1
        $self Later NodeRefresh $m
    }

    method NodeRefresh {mxid} {
        dict unset NodeDue $mxid
        if {!$Live} return
        $self QueryNative $mxid [myproc Ignore]
    }

    # ---- to-device (megolm-0 §3) ---------------------------------------------------

    # MSGS ({mxid dev text} ...) of native users as <message/> stanzas to
    # their bare JIDs, each under TODEVICE_MAX; the {mxid dev ...} that
    # could not go (a user met at no JID).
    method ToDeviceNative {etype msgs} {
        set failed {}
        set by [dict create]
        foreach m $msgs {
            lassign $m mxid dev content
            set jid [$self JidOf $mxid]
            if {$jid eq ""} { lappend failed $mxid $dev; continue }
            dict lappend by $jid [list $dev [::tacky::xmpp::matrix::jtext $content]]
        }
        set max $::tacky::xmpp::client::matrix::TODEVICE_MAX
        dict for {jid list} $by {
            set cur {}
            set size 0
            foreach e $list {
                set n [string length [encoding convertto utf-8 [lindex $e 1]]]
                if {[llength $cur] && $size + $n > $max} {
                    $self WriteToDevice $jid $etype $cur
                    set cur {}
                    set size 0
                }
                lappend cur $e
                incr size $n
            }
            if {[llength $cur]} { $self WriteToDevice $jid $etype $cur }
        }
        return $failed
    }

    method WriteToDevice {jid etype list} {
        set txn [::tacky::xmpp::matrix::txn_id]
        if {[catch {$client write [j message -to $jid -type chat -id $txn {
            j to-device -ns $::tacky::xmpp::client::matrix::NSM -type $etype -txn $txn {
                foreach e $list { j device -id [lindex $e 0] -body [lindex $e 1] }
            }
            j store -ns urn:xmpp:hints
        }]} err]} {
            jlog inform "matrix: a $etype to-device for $jid was not written: $err"
        }
    }

    # A <to-device/> that came (live, a carbon, the archive): 1 always (the
    # stanza is this module's and no row). Taken only as megolm-0 §3 has
    # it: no groupchat, no room's private message, addressed to our own
    # bare JID, not our own echo; each <device/> for this device (or `*`)
    # once, filed in the inbox and worked through in order.
    method OnNativeToDevice {stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            $self OnToDeviceBounced $stanza
            return 1
        }
        if {[xsearch $stanza -get @type] eq "groupchat" || ![$self Enabled] || $Acc eq ""} { return 1 }
        set td [xsearch $stanza to-device -ns $::tacky::xmpp::client::matrix::NSM -get node]
        set from [xsearch $stanza -get @from]
        set to [xsearch $stanza -get @to]
        set me [$client bare]
        if {$from eq ""} { set from $me }
        if {[catch {jid norm $from} full] || [catch {jid norm [jid bare $from]} fb]} { return 1 }
        if {$to ne "" && ([catch {jid norm [jid bare $to]} tb] || $tb ne $me)} { return 1 }
        if {$full eq [jid norm [$client cget -jid]]} { return 1 }
        if {![catch {$client muc IsKnown $fb} room] && $room} { return 1 }
        set sender [$self MxidOfJid $fb]
        if {$sender eq ""} { return 1 }
        set etype [xsearch $td -get @type]
        set txn [xsearch $td -get @txn]
        # Ours: this device's id, and the ids it had before with the same
        # keys (megolm-0 §1.2: a resource the server made it change moves
        # the id; what was sent to the old one while it was away is still
        # sealed to this device's keys).
        set mine [linsert [$self A retired {}] 0 [$self OwnDevice]]
        set ops {}
        set seq [$self Get seq 0]
        set seen [$self Get tdseen]
        set took 0
        foreach d [xsearch $td device] {
            set id [xsearch $d -get @id]
            if {$id ni $mine && $id ne "*"} continue
            set text [string trim [xsearch $d -get body]]
            if {$text eq "" || [string length $text] > 2 * $::tacky::xmpp::client::matrix::TODEVICE_MAX} continue
            set mark [string range [binary encode hex [::tacky::crypto::digest sha-256 \
                [encoding convertto utf-8 "$sender\x00$etype\x00$txn\x00$id\x00$text"]]] 0 31]
            if {[dict exists $seen $mark]} continue
            dict set seen $mark 1
            incr seq
            set node [j to-device -ns $::tacky::xmpp::client::matrix::NS -type $etype -sender $sender -body $text]
            lappend ops [$self PutOp inbox/[format %020d $seq] \
                [dict create tag to-device sender $sender at [tacky::clock milliseconds] \
                    xml [::tacky::core::xml::write $node]]]
            incr took
        }
        if {!$took} { return 1 }
        $self NoteJid $sender $fb
        set over [expr {[dict size $seen] - $::tacky::xmpp::client::matrix::TDSEEN_MAX}]
        if {$over > 0} { set seen [dict remove $seen {*}[lrange [dict keys $seen] 0 $over-1]] }
        lappend ops [$self PutOp seq $seq] [$self PutOp tdseen $seen]
        $store commit $ops
        $self Work
        return 1
    }

    # The account archive's copy of a stanza (message.tcl's catch-up): 1
    # when it is a to-device message, which is taken here and is no row.
    method TakesArchived {node} {
        if {[ToDeviceNode $node] eq ""} { return 0 }
        $self OnNativeToDevice $node
        return 1
    }

    # Our <to-device/> came back as an error (the peer's server or the
    # gateway could not deliver it): the devices it named, or every device
    # of that account when it names none, did not get what it carried, so
    # no outbound session counts them as having its key and the next send
    # shares it again.
    method OnToDeviceBounced {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq "" || [catch {jid norm [jid bare $from]} fb]} return
        # Only a bounce of what we sent there: an error "from" a JID we
        # wrote to (never one a stranger makes up for an account we share
        # nothing with).
        set m [$self MxidOfJid $fb]
        if {$m eq "" || [$self JidOf $m] ne $fb} return
        set td [xsearch $stanza to-device -ns $::tacky::xmpp::client::matrix::NSM -get node]
        set named [if {$td ne ""} {xsearch $td device -gather @id}]
        set n 0
        foreach k [$self Keys megolm_out/*] {
            set o [$self Get $k]
            set shared [dict getdef $o shared {}]
            set changed 0
            dict for {who v} $shared {
                if {$v ne "1"} continue
                set i [string last / $who]
                if {[string range $who 0 $i-1] ne $m} continue
                if {[llength $named] && [string range $who $i+1 end] ni $named} continue
                dict unset shared $who
                set changed 1
            }
            if {$changed} {
                dict set o shared $shared
                $self Put $k $o
                incr n
            }
        }
        if {$n} { jlog inform "matrix: a to-device message to $fb came back; its room keys go again at the next send" }
    }

    # ---- the one-time-key pool (megolm-0 §4.1) -----------------------------------

    # Which service takes one-time keys from our pool node, worked out once
    # a session (ChooseClaim): our own server when it advertises the claim
    # service, else the entity of its disco#items with the feature whose JID
    # is lowest, else none. Without one there is no pool: one nobody can
    # take from atomically could only be misused.

    # Our account's disco#info. One that did not come (-pep unknown) says
    # nothing of the server, so nothing is chosen on it.
    method OnOwnInfo {args} {
        if {[dict getdef $args -pep unknown] ne "unknown"} {
            set OwnClaim [expr {$::tacky::xmpp::megolm::F_CLAIM in [dict getdef $args -features {}]}]
        }
        $self ChooseClaim
    }

    method ChooseClaim {} {
        if {$ClaimChosen || !$Live || ![$self Enabled] || $Acc eq ""} return
        if {$OwnClaim eq "1"} { $self TakeClaimService server; return }
        if {$OwnClaim eq "" || !$ClaimWalked} return
        if {$ListedClaim eq ""} { $self TakeClaimService ""; return }
        # The server's own word once more, of its domain: a listed service
        # looks for the feature there, and the server's claim always wins.
        if {$ClaimAsking} return
        set ClaimAsking 1
        ::tacky::disco::ask $client [jid domain [$client bare]] [mymethod OnDomainClaim $PoolGen]
    }

    method OnDomainClaim {gen stanza} {
        if {$gen != $PoolGen || $ClaimChosen} return
        set ClaimAsking 0
        if {!$Live || ![$self Enabled] || $Acc eq ""} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set has [expr {$::tacky::xmpp::megolm::F_CLAIM in [xsearch $stanza query feature -gather @var]}]
        } elseif {[lindex [$self ErrorOf $stanza] 0] in {service-unavailable feature-not-implemented item-not-found}} {
            set has 0
        } else {
            jlog inform "matrix: the server did not describe itself; no claim service is chosen this session"
            return
        }
        $self TakeClaimService [if {$has} {string cat "server"} else {string cat $ListedClaim}]
    }

    # The session's claim service: `server`, a listed service's JID or "".
    # A listed one is asked which of our keys it handed out (AskClaimed),
    # then the pool is counted. The choice is kept in the `pool` row.
    method TakeClaimService {svc} {
        set ClaimChosen 1
        set ClaimAt $svc
        set row [$self Get pool]
        set last [dict getdef $row service ""]
        if {$last ne $svc} {
            jlog inform "matrix: the account's claim service is [if {$svc eq ""} {string cat "none"} else {string cat $svc}][if {$last ne ""} {string cat " (was $last)"}]"
            dict set row service $svc
            dict set row asked 0
            # A listed service has the pool from here on, whatever comes
            # after it, until the pool is replaced (PoolReplace).
            if {$svc ni {"" server} && [dict getdef $row had ""] eq ""} { dict set row had $svc }
            if {$svc ne ""} { dict unset row left }
            $self Put pool $row
        }
        if {$svc eq ""} {
            if {![dict getdef $row left 0] && ([dict size $row] || [llength [$self A retired {}]])} {
                set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::POOL_LEAVE_MS [mymethod PoolLeave]]
            }
            return
        }
        if {$svc eq "server"} { $self PoolCheck; return }
        $self AskClaimed
    }

    # The listed service asked which keys it handed out: what a notice we
    # missed said, and, of a service that has no record of us, the start of
    # one. It counts everything then in the pool as handed out, so a service
    # new to us is asked before any key is published for it.
    method AskClaimed {} {
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer }
        set PoolTimer ""
        if {!$Live || $ClaimAt in {"" server}} return
        $self Iq get $ClaimAt [j claimed -ns $::tacky::xmpp::client::matrix::NSM -device [$self OwnDevice]] \
            [mymethod OnClaimedList $PoolGen]
    }

    method OnClaimedList {gen verdict answer} {
        if {$gen != $PoolGen} return
        if {$verdict eq "ok"} {
            $self PoolHandedOut [xsearch $answer claimed -ns $::tacky::xmpp::client::matrix::NSM -get node] 1
            set row [$self Get pool]
            if {![dict getdef $row asked 0]} {
                dict set row asked 1
                $self Put pool $row
            }
        } else {
            jlog inform "matrix: $ClaimAt did not say which one-time keys it handed out: [ErrorText $answer]"
            # Never answered yet: no pool for it until it has.
            if {![dict getdef [$self Get pool] asked 0]} {
                if {$Live && $PoolTimer eq ""} {
                    set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::CLAIMED_RETRY_MS [mymethod AskClaimed]]
                }
                return
            }
        }
        $self PoolCheck
    }

    # A <claimed/> message: 1 when it is our claim service's, whose JID our
    # own server stamps. Anyone else's (a room's, an occupant's, another
    # account's, an unrelated entity's, a carbon of a real one) is 0 and
    # changes nothing. One before the choice is made is not taken either:
    # the choice asks for the same list.
    method OnClaimed {stanza claimed} {
        if {!$ClaimChosen || $ClaimAt in {"" server} || !$Live || ![$self Enabled]} { return 0 }
        if {[xsearch $stanza -get @type] in {error groupchat}} { return 0 }
        if {![catch {$client IsCarbon} carbon] && $carbon ne ""} { return 0 }
        if {[catch {jid norm [xsearch $stanza -get @from]} from] || $from ne $ClaimAt} { return 0 }
        set to [xsearch $stanza -get @to]
        if {$to ne "" && ([catch {jid norm [jid bare $to]} tb] || $tb ne [$client bare])} { return 0 }
        $self PoolHandedOut $claimed
        $self PoolLow
        return 1
    }

    # The <key id/> children of CLAIMED that are this device's: retracted.
    # ASKED 1: the answer to our own question, whose keys are this device's
    # with no name on them. The private halves stay (the Olm account keeps
    # them), as a session made with one is still to come.
    method PoolHandedOut {claimed {asked 0}} {
        if {$claimed eq ""} return
        set own [$self OwnDevice]
        set n 0
        foreach k [xsearch $claimed key] {
            set of [xsearch $k -get @device]
            if {$of ne $own && !($asked && $of eq "")} continue
            if {![regexp {^signed_curve25519:(.+)$} [xsearch $k -get @id] -> short]} continue
            if {[incr n] > $::tacky::xmpp::client::matrix::POOL_NAMED_MAX} break
            if {$PoolSeen && ![dict exists $PoolKeys $short]} continue
            $self PoolRetract $short
        }
    }

    # Our pool item of key SHORT retracted, once a session. PUB: the key,
    # when a pre-key message used it, forgotten from the `pool` row's used
    # keys once the item is gone.
    method PoolRetract {short {pub ""}} {
        if {[dict exists $PoolGone $short]} return
        dict set PoolGone $short 1
        dict unset PoolKeys $short
        $self PoolItemGone [$self OwnDevice].$short [mymethod OnPoolRetracted $PoolGen $short $pub]
    }

    method PoolItemGone {id cmd} {
        $self Iq set [$client bare] [j pubsub -ns http://jabber.org/protocol/pubsub {
            j retract -node $::tacky::xmpp::megolm::NS_OTK { j item -id $id }
        }] $cmd
    }

    method OnPoolRetracted {gen short pub verdict answer} {
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} {
            jlog inform "matrix: the used one-time key $short was not retracted: [ErrorText $answer]"
            if {$gen == $PoolGen} { dict unset PoolGone $short }
            return
        }
        if {$pub ne ""} { $self PoolForget [list $pub] }
    }

    # Keys taken out of the `pool` row's used ones.
    method PoolForget {pubs} {
        set row [$self Get pool]
        set used [dict getdef $row used {}]
        set left [lmap p $used { if {$p in $pubs} continue; set p }]
        if {$left eq $used} return
        dict set row used $left
        $self Put pool $row
    }

    # The keys given to live claims and not used yet, of the last 24 hours:
    # {pub {ms asker} ...}, oldest first. One stamped in the future (the clock
    # was put back) counts from now, as PoolSent has it.
    method LiveOpen {now} {
        set out [dict create]
        dict for {pub e} [$self Get live {}] {
            lassign $e at who
            if {$now - $at >= 86400000} continue
            dict set out $pub [list [expr {min($at, $now)}] $who]
        }
        return $out
    }

    proc AskerKey {bare} {
        string range [binary encode base64 [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $bare]]] 0 15
    }

    # A pre-key message used the key PUB of a live claim: it is open no more.
    method LiveUsedOps {pub} {
        set open [$self Get live {}]
        if {$pub eq "" || ![dict exists $open $pub]} { return {} }
        list [$self PutOp live [dict remove $open $pub]]
    }

    # A pre-key message used our one-time key PUB: the op that remembers
    # it with the session it made, until its pool item is known to be gone
    # ({} for a key that is in no pool: a live claim's, the fallback key).
    method PoolUsedOps {pub} {
        if {$pub eq "" || ![$self Has pool]} { return {} }
        if {$PoolSeen && $pub ni [dict values $PoolKeys]} { return {} }
        set row [$self Get pool]
        set used [dict getdef $row used {}]
        if {$pub in $used} { return {} }
        dict set row used [lrange [linsert $used end $pub] end-[expr {$::tacky::xmpp::client::matrix::POOL_NAMED_MAX - 1}] end]
        list [$self PutOp pool $row]
    }

    # And its item retracted, now when the pool was read this session, else
    # when it is (OnPool).
    method PoolUsed {pub} {
        if {$pub eq "" || !$Live || !$PoolSeen} return
        dict for {short p} $PoolKeys {
            if {$p ne $pub} continue
            $self PoolRetract $short $pub
            $self PoolLow
            return
        }
    }

    # The pool topped up when what we know to be left is under OTK_LOW
    # (while the next round, or the day's end, is not waited for already).
    method PoolLow {} {
        if {$PoolSeen && $PoolTimer eq ""
                && [dict size $PoolKeys] < $::tacky::xmpp::client::matrix::OTK_LOW} { $self PoolCheck }
    }

    # The pool counted, and topped up to OTK_TARGET when under OTK_LOW,
    # POOL_BATCH keys at a time, POOL_PAUSE_MS between (each round counts
    # again: what was claimed meanwhile is made up for).
    method PoolCheck {} {
        # A listed service that never answered us has no pool yet, and the
        # timer is the next question's (AskClaimed).
        if {$ClaimAt ni {"" server} && ![dict getdef [$self Get pool] asked 0]} return
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer }
        set PoolTimer ""
        if {!$Live || $Uploading || $ClaimAt eq "" || [$self OwnDevice] eq ""} return
        set Uploading 1
        $self Iq get [$client bare] [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::tacky::xmpp::megolm::NS_OTK
        }] [mymethod OnPool $PoolGen]
    }

    method OnPool {gen verdict answer} {
        if {$gen != $PoolGen} return
        set Uploading 0
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} {
            jlog inform "matrix: the one-time-key pool was not read: [ErrorText $answer]"
            return
        }
        set dev [$self OwnDevice]
        set used [dict getdef [$self Get pool] used {}]
        set retired [$self A retired {}]
        set had [dict getdef [$self Get pool] had ""]
        set replace [expr {$had ne "" && $had ne $ClaimAt}]
        set old {}
        set keys [dict create]
        set spent [dict create]
        if {$verdict eq "ok"} {
            foreach item [xsearch $answer pubsub items item] {
                set id [xsearch $item -get @id]
                set dot [string first . $id]
                set of [string range $id 0 $dot-1]
                set short [string range $id $dot+1 end]
                if {$of ne $dev} {
                    # A device id this one had before (megolm-0 §1.2): that
                    # device is gone, and its items with it.
                    if {$of ne "" && $of in $retired} { $self PoolItemGone $id [myproc Ignore] }
                    continue
                }
                if {$replace} { lappend old $short; continue }
                if {[dict exists $PoolGone $short]} continue
                set pub [dict getdef $PoolKeys $short ""]
                if {$pub eq ""} {
                    catch {set pub [::tacky::xmpp::matrix::jval \
                        [::tacky::xmpp::matrix::jparse [xsearch $item key -get body]] key]}
                }
                if {$pub ne "" && $pub in $used} {
                    dict set spent $short $pub
                } else {
                    dict set keys $short $pub
                }
            }
        }
        set PoolKeys $keys
        set PoolSeen 1
        if {$replace} {
            if {[llength $old]} { $self PoolReplace $old; return }
            $self PoolReplaced
        }
        # Used keys that have no item here any more need no retraction.
        $self PoolForget [lmap p $used { if {$p in [dict values $spent]} continue; set p }]
        dict for {short pub} $spent { $self PoolRetract $short $pub }
        set have [dict size $PoolKeys]
        if {$have >= $::tacky::xmpp::client::matrix::OTK_TARGET
                || (!$PoolFilling && $have >= $::tacky::xmpp::client::matrix::OTK_LOW)} {
            set PoolFilling 0
            return
        }
        set PoolFilling 1
        set need [expr {$::tacky::xmpp::client::matrix::OTK_TARGET - $have}]
        set max [::tacky::olm account max_one_time_keys $Acc]
        if {$need > $max} { set need $max }
        if {$need > $::tacky::xmpp::client::matrix::POOL_BATCH} { set need $::tacky::xmpp::client::matrix::POOL_BATCH }
        # No more than POOL_PER_DAY new keys in any 24 hours, over restarts
        # too: past that the filling goes on when the oldest are a day old.
        set now [tacky::clock milliseconds]
        set sent [$self PoolSent $now]
        set room $::tacky::xmpp::client::matrix::POOL_PER_DAY
        foreach {at n} $sent { incr room -$n }
        if {$room <= 0} {
            jlog inform "matrix: $::tacky::xmpp::client::matrix::POOL_PER_DAY one-time keys published in a day; the pool waits"
            set PoolTimer [tacky::clock after [expr {[lindex $sent 0] + 86400000 - $now + 1000}] [mymethod PoolCheck]]
            return
        }
        if {$need > $room} { set need $room }
        # Keys of ours still unpublished (a live claim's in flight) are not
        # the pool's: only what is made here goes there.
        if {[llength [::tacky::olm account one_time_keys $Acc]]} return
        ::tacky::olm account generate_one_time_keys $Acc $need
        set otks [::tacky::xmpp::matrix::one_time_keys_json $Acc [$self OwnMxid] $dev]
        set ns $::tacky::xmpp::client::matrix::NSM
        set ids [::tacky::xmpp::matrix::jkeys $otks]
        if {![llength $ids]} return
        # Spoken for and stored before they go out: one the server took in
        # must never be handed out again by a live claim, nor its id be made
        # again for another key by a device that died before the answer.
        ::tacky::olm account mark_published $Acc
        # The day's count goes with it (PoolSent).
        set row [$self Get pool]
        dict set row sent [linsert $sent end $now [llength $ids]]
        $store commit [list [$self AccountOp] [$self PutOp pool $row]]
        set Uploading 1
        set PoolLeft [llength $ids]
        set PoolOk 1
        foreach id $ids {
            set short [string range $id [string length signed_curve25519:] end]
            set obj [::tacky::xmpp::matrix::jget $otks $id]
            dict set PoolKeys $short [::tacky::xmpp::matrix::jval $obj key]
            $client pubsub publishItem $::tacky::xmpp::megolm::NS_OTK [j item -id $dev.$short {
                j key -ns $ns -device $dev -id $id -body [::tacky::xmpp::matrix::jtext $obj]
            }] {pubsub#access_model open pubsub#persist_items true pubsub#max_items max} \
                [mymethod OnPoolPublished $PoolGen]
        }
    }

    # A listed service had this pool and another claim service has it now:
    # the last one may have handed out any of the items SHORTS with its
    # notice lost, and the new one would hand them out again. All of them
    # retracted, and only when every retraction is answered is a key
    # published (the pool counted again).
    method PoolReplace {shorts} {
        jlog inform "matrix: the one-time-key pool another claim service had is replaced"
        set Uploading 1
        set PoolLeft [llength $shorts]
        set PoolOk 1
        foreach short $shorts {
            dict set PoolGone $short 1
            $self PoolItemGone [$self OwnDevice].$short [mymethod OnPoolOldGone $PoolGen]
        }
    }

    method OnPoolOldGone {gen verdict answer} {
        if {$gen != $PoolGen} return
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} { set PoolOk $answer }
        if {[incr PoolLeft -1] > 0} return
        set Uploading 0
        if {$PoolOk ne "1"} {
            jlog warn "matrix: the last claim service's one-time keys were not all retracted, none is published yet: [ErrorText $PoolOk]"
            if {$Live && $PoolTimer eq ""} {
                set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::CLAIMED_RETRY_MS [mymethod PoolCheck]]
            }
            return
        }
        $self PoolReplaced
        $self PoolCheck
    }

    # No service takes from our pool (TakeClaimService ""): it goes from the
    # node, once, a few items at a time, and nothing is published until there
    # is a service again. Only where that is certain: the server's domain says
    # it has no claim, and the listed service the pool was for is not one that
    # merely did not answer (search Unsaid). A link lost, or a retraction
    # refused, on the way: the next session goes on with what the node still
    # has. The private halves stay, as those of any published key.
    method PoolLeave {} {
        set PoolTimer ""
        if {!$Live || $ClaimAt ne "" || !$ClaimChosen || [$self OwnDevice] eq ""} return
        set had [dict getdef [$self Get pool] had ""]
        if {$had ne "" && ([catch {$client search Unsaid $had} open] || $open)} return
        ::tacky::disco::ask $client [jid domain [$client bare]] [mymethod OnLeaveDomain $PoolGen]
    }

    method OnLeaveDomain {gen stanza} {
        if {$gen != $PoolGen || [xsearch $stanza -get @type] ne "result"
                || $::tacky::xmpp::megolm::F_CLAIM in [xsearch $stanza query feature -gather @var]} return
        $self Iq get [$client bare] [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::tacky::xmpp::megolm::NS_OTK
        }] [mymethod OnLeavePool $gen]
    }

    method OnLeavePool {gen verdict answer} {
        if {$gen != $PoolGen} return
        set ids {}
        if {$verdict eq "ok"} {
            set mine [linsert [$self A retired {}] 0 [$self OwnDevice]]
            foreach item [xsearch $answer pubsub items item] {
                set id [xsearch $item -get @id]
                if {[string range $id 0 [string first . $id]-1] in $mine} { lappend ids $id }
            }
        } elseif {[lindex $answer 0] ne "item-not-found"} {
            return
        }
        if {[llength $ids]} { jlog inform "matrix: no claim service: [llength $ids] one-time key(s) taken off the node" }
        $self LeaveNext $gen $ids
    }

    method LeaveNext {gen ids} {
        set PoolTimer ""
        if {$gen != $PoolGen || !$Live} return
        if {![llength $ids]} {
            # `had` and the used keys spoke of items that are gone.
            set row [dict remove [$self Get pool] had used]
            dict set row left 1
            $self Put pool $row
            return
        }
        set n $::tacky::xmpp::client::matrix::POOL_BATCH
        set now [lrange $ids 0 $n-1]
        set PoolLeft [llength $now]
        set PoolOk 1
        foreach id $now { $self PoolItemGone $id [mymethod OnLeft $gen [lrange $ids $n end]] }
    }

    method OnLeft {gen rest verdict answer} {
        if {$gen != $PoolGen} return
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} { set PoolOk $answer }
        if {[incr PoolLeft -1] > 0} return
        if {$PoolOk ne "1"} {
            jlog inform "matrix: a one-time key was not taken off the node, tried again next session: [ErrorText $PoolOk]"
            return
        }
        set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::POOL_PAUSE_MS [mymethod LeaveNext $gen $rest]]
    }

    # The pool holds nothing the last service saw: it is this one's.
    method PoolReplaced {} {
        set row [$self Get pool]
        dict set row had [if {$ClaimAt eq "server"} {string cat ""} else {string cat $ClaimAt}]
        $self Put pool $row
    }

    # {ms count ...} of the keys published in the last 24 hours, oldest
    # first. One stamped in the future (the clock was put back) counts from
    # now, and is stored so: it holds the pool for a day at most.
    method PoolSent {now} {
        set out {}
        set moved 0
        set row [$self Get pool]
        foreach {at n} [dict getdef $row sent {}] {
            if {$now - $at >= 86400000} continue
            if {$at > $now} { set at $now; set moved 1 }
            lappend out $at $n
        }
        if {$moved} {
            dict set row sent $out
            $self Put pool $row
        }
        return $out
    }

    method OnPoolPublished {gen stanza} {
        if {$gen != $PoolGen} return
        if {[xsearch $stanza -get @type] ne "result"} { set PoolOk 0 }
        if {[incr PoolLeft -1] > 0} return
        set Uploading 0
        # The next few after a pause; a round that failed ends the filling
        # until the next connect.
        if {!$PoolOk} {
            jlog warn "matrix: the one-time-key pool was not published whole: [ErrorText [$self ErrorOf $stanza]]"
            set PoolFilling 0
            return
        }
        if {$PoolFilling && $Live && $PoolTimer eq ""} {
            set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::POOL_PAUSE_MS [mymethod PoolCheck]]
        }
    }

    # ---- one-time keys (megolm-0 §4) ----------------------------------------------

    # A claim for native devices ({mxid dev ...}): the server's claim, the
    # claim service that server lists, the live claim, the fallback key, in
    # that order per device; CMD hears the {mxid dev key} list. A domain
    # whose server answered that it has no claim service is not asked again
    # this session, until what it lists is due to be looked up again.
    method ClaimNative {devs cmd} {
        set tok [incr ClaimSeq]
        dict set ClaimWait $tok [dict create left [expr {[llength $devs] / 2}] out {} cmd $cmd]
        $self ClaimSlice $tok $devs
    }
    method ClaimSlice {tok devs} {
        # (A new session's claims are its own: ClaimWait was emptied.)
        if {![dict exists $ClaimWait $tok]} return
        set n [expr {2 * $::tacky::xmpp::client::matrix::OLM_SLICE}]
        if {[llength $devs] > $n} { $self Later ClaimSlice $tok [lrange $devs $n end] }
        foreach {m d} [lrange $devs 0 $n-1] {
            set jid [$self JidOf $m]
            if {$jid eq ""} { $self ClaimLive $tok $m $d; continue }
            if {![$self IsMatrix $jid]} {
                set domain [jid domain $jid]
                if {[dict exists $ListedAt $domain]
                        && [tacky::clock milliseconds] >= [dict get $ListedAt $domain until]} {
                    dict unset ListedAt $domain
                    dict unset NoClaim $domain
                }
                if {[dict exists $NoClaim $domain]} {
                    if {[dict get $NoClaim $domain] eq "service-unavailable"} {
                        $self ClaimListed $tok $m $d
                    } else {
                        $self ClaimLive $tok $m $d
                    }
                    continue
                }
            }
            $self Iq get $jid [$self ClaimPayload $d] [mymethod OnClaim server $tok $m $d]
        }
    }

    method ClaimPayload {dev} {
        j claim -ns $::tacky::xmpp::client::matrix::NSM { j key -device $dev }
    }

    # The claim of (M, D) at the service the claimed account's own server
    # lists, never one of ours or anybody else's word: the entity of that
    # domain's disco#items with the feature whose JID is lowest, the rule
    # its device follows. Looked up once and remembered (ListedAt); claims
    # that come meanwhile wait for it, LISTED_WAIT_MS at most.
    method ClaimListed {tok m d} {
        set domain [jid domain [$self JidOf $m]]
        if {[dict exists $ListedAt $domain]} {
            $self ClaimFromListed [dict get $ListedAt $domain jid] $tok $m $d
            return
        }
        if {[dict exists $ListedWalk $domain]} {
            if {[dict get $ListedWalk $domain late]} {
                $self ClaimLive $tok $m $d
            } else {
                dict set ListedWalk $domain wait [linsert [dict get $ListedWalk $domain wait] end [list $tok $m $d]]
            }
            return
        }
        set id [incr ListedSeq]
        dict set ListedWalk $domain [dict create id $id wait [list [list $tok $m $d]] late 0 jids {} state {} \
            timer [tacky::clock after $::tacky::xmpp::client::matrix::LISTED_WAIT_MS [mymethod ListedLate $domain $id]]]
        $client disco collect $domain "" [mymethod ListedItems $domain $id] [mymethod ListedFailed $domain $id] 0
    }

    method ListedIs {domain id} {
        expr {[dict exists $ListedWalk $domain] && [dict get $ListedWalk $domain id] == $id}
    }

    # The claims stop waiting; the walk goes on for the next ones.
    method ListedLate {domain id} {
        if {![$self ListedIs $domain $id]} return
        set wait [dict get $ListedWalk $domain wait]
        dict set ListedWalk $domain late 1
        dict set ListedWalk $domain wait {}
        dict set ListedWalk $domain timer ""
        foreach w $wait { $self ClaimLive {*}$w }
    }

    method ListedFailed {domain id message} {
        if {[$self ListedIs $domain $id]} { $self ListedDone $domain "" 0 }
    }

    method ListedItems {domain id items} {
        if {![$self ListedIs $domain $id]} return
        set jids {}
        foreach it $items {
            if {[dict get $it node] ne "" || [catch {jid norm [dict get $it jid]} j]} continue
            lappend jids $j
        }
        dict set ListedWalk $domain jids [lrange [::tacky::xmpp::megolm::claim_order $jids] 0 \
            [expr {$::tacky::xmpp::client::matrix::LISTED_MAX - 1}]]
        $self ListedNext $domain $id
    }

    # The lowest JID with the feature once every lower one has answered;
    # until then LISTED_ASKS disco#info at a time, lowest first.
    method ListedNext {domain id} {
        set asked 0
        set sure 1
        foreach j [dict get $ListedWalk $domain jids] {
            set st [dict getdef [dict get $ListedWalk $domain state] $j ""]
            if {$st eq "yes" && !$asked} { $self ListedDone $domain $j $sure; return }
            if {$st eq "unsure"} { set sure 0 }
            if {$st in {yes no unsure}} continue
            if {[incr asked] > $::tacky::xmpp::client::matrix::LISTED_ASKS} return
            if {$st eq "asked"} continue
            dict set ListedWalk $domain state $j asked
            ::tacky::disco::ask $client $j [mymethod ListedInfo $domain $id $j]
            # (An answer kept this session comes at once, and may have
            # ended the walk or gone on with it.)
            if {![$self ListedIs $domain $id]
                    || [dict get $ListedWalk $domain state $j] ne "asked"} return
        }
        if {!$asked} { $self ListedDone $domain "" $sure }
    }

    method ListedInfo {domain id j stanza} {
        if {![$self ListedIs $domain $id]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set st [expr {$::tacky::xmpp::megolm::F_CLAIM in [xsearch $stanza query feature -gather @var] ? "yes" : "no"}]
        } else {
            set st [expr {[lindex [$self ErrorOf $stanza] 0] in {feature-not-implemented item-not-found} ? "no" : "unsure"}]
        }
        dict set ListedWalk $domain state $j $st
        $self ListedNext $domain $id
    }

    # What DOMAIN lists: SVC, or "" for no claim service. Remembered for a
    # day, or an hour when there is none or not everybody answered.
    method ListedDone {domain svc sure} {
        set w [dict get $ListedWalk $domain]
        dict unset ListedWalk $domain
        if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        set keep [expr {$svc ne "" && $sure ? $::tacky::xmpp::client::matrix::LISTED_KEEP_MS
            : $::tacky::xmpp::client::matrix::LISTED_RETRY_MS}]
        dict set ListedAt $domain [dict create jid $svc until [expr {[tacky::clock milliseconds] + $keep}]]
        foreach c [dict get $w wait] { $self ClaimFromListed $svc {*}$c }
    }

    method ClaimFromListed {svc tok m d} {
        if {$svc eq ""} { $self ClaimLive $tok $m $d; return }
        $self Iq get $svc [j claim -ns $::tacky::xmpp::client::matrix::NSM -jid [$self JidOf $m] { j key -device $d }] \
            [mymethod OnClaim listed $tok $m $d]
    }

    # The full JID of device DEV of MXID among the resources we see of its
    # account (megolm-0 §1.2's strong rule), "" for none.
    method FullJidOf {mxid dev} {
        set jid [$self JidOf $mxid]
        set d [$self Get device/$mxid/$dev]
        if {$jid eq "" || $d eq ""} { return "" }
        set resources {}
        catch {set resources [dict keys [$client presence resources -jid $jid]]}
        foreach r $resources {
            if {$r eq ""} continue
            if {[::tacky::xmpp::megolm::bound_to $jid/$r $dev [dict get $d ed25519]]} { return $jid/$r }
        }
        return ""
    }

    method ClaimLive {tok m d} {
        set full [$self FullJidOf $m $d]
        if {$full eq "" || $full eq [jid norm [$client cget -jid]]} {
            $self ClaimDone $tok $m $d [$self FallbackOf $m $d]
            return
        }
        $self Iq get $full [$self ClaimPayload $d] [mymethod OnClaimLive $full $tok $m $d]
    }

    # The answer of the resource FULL. By megolm-0 §2.1 the device must be
    # §1.2's for that JID, by its keys as they are known now: a node read
    # while the claim was out may have changed or blocked them.
    method OnClaimLive {full tok m d verdict answer} {
        set dev [$self Get device/$m/$d]
        if {$verdict eq "ok" && ($dev eq "" || [dict getdef $dev trust ""] eq "blocked"
                || [catch {jid norm [xsearch $answer -get @from]} from] || $from ne [jid norm $full]
                || ![::tacky::xmpp::megolm::bound_to $full $d [dict get $dev ed25519]])} {
            jlog inform "matrix: a live claim's answer for $m $d is not that device's; not taken"
            set verdict refused
        }
        $self OnClaim live $tok $m $d $verdict $answer
    }

    method FallbackOf {m d} {
        dict getdef [dict getdef [$self Get devx/$m/$d] fallback {}] key ""
    }

    method OnClaim {how tok m d verdict answer} {
        set key ""
        if {$verdict eq "ok"} {
            set dev [$self Get device/$m/$d]
            foreach k [xsearch $answer claim key] {
                if {[xsearch $k -get @device] ne $d || $dev eq ""} continue
                if {[catch {
                    set obj [::tacky::xmpp::matrix::jparse [xsearch $k -get body]]
                    ::tacky::xmpp::matrix::check_key_object $obj $m $d [dict get $dev ed25519]
                } key]} {
                    jlog inform "matrix: a claimed key of $m $d refused: $key"
                    set key ""
                }
                break
            }
        } elseif {$how eq "server"} {
            # No claim service there (RFC 6121: service-unavailable for an
            # iq to a bare JID nobody answers): not asked again this session;
            # on that word alone the service it lists is.
            # (A gateway's user is asked every time: the gateway is the
            # only way to its keys.)
            set jid [$self JidOf $m]
            if {$jid ne "" && ![$self IsMatrix $jid]} {
                dict set NoClaim [jid domain $jid] [lindex $answer 0]
                if {[lindex $answer 0] eq "service-unavailable"} {
                    $self ClaimListed $tok $m $d
                    return
                }
            }
        } elseif {$how eq "listed"} {
            jlog inform "matrix: the claim service for $m gave no key: [ErrorText $answer]"
            if {[lindex $answer 0] in {service-unavailable feature-not-implemented remote-server-not-found
                    remote-server-timeout}} {
                # Gone, or no claim service any more: left alone for a while.
                dict set ListedAt [jid domain [$self JidOf $m]] [dict create jid "" \
                    until [expr {[tacky::clock milliseconds] + $::tacky::xmpp::client::matrix::LISTED_RETRY_MS}]]
            }
        }
        if {$key eq "" && $how in {server listed}} {
            $self ClaimLive $tok $m $d
            return
        }
        if {$key eq ""} { set key [$self FallbackOf $m $d] }
        $self ClaimDone $tok $m $d $key
    }

    method ClaimDone {tok m d key} {
        if {![dict exists $ClaimWait $tok]} return
        set w [dict get $ClaimWait $tok]
        if {$key ne ""} { dict lappend w out [list $m $d $key] }
        dict incr w left -1
        if {[dict get $w left] > 0} {
            dict set ClaimWait $tok $w
            return
        }
        dict unset ClaimWait $tok
        {*}[dict get $w cmd] [dict get $w out]
    }

    # An iq of megolm/0 to this device: a live claim (megolm-0 §4.2). One
    # fresh one-time key per <key/> naming this device, at most
    # CLAIM_PER_MIN a minute per asking account and CLAIM_ALL_PER_MIN in
    # all, at most CLAIM_OPEN_EACH and CLAIM_OPEN of them given and not used
    # in a day, the fallback key over that or while keys of ours wait to be
    # published; <missing/> for any other device. The askers' table drops
    # those with nothing in the last minute when it grows past 256 (a reset
    # of it, until FR13 C7, gave 257 fresh askers a new allowance each).
    method OnNativeIq {stanza} {
        if {![$self Enabled] || $Acc eq "" || [$self OwnDevice] eq ""} { Fail service-unavailable }
        set claim [xsearch $stanza claim -ns $::tacky::xmpp::client::matrix::NSM -get node]
        if {$claim eq "" || [xsearch $stanza -get @type] ne "get"} { Fail feature-not-implemented }
        if {[catch {jid norm [jid bare [xsearch $stanza -get @from]]} asker]} { Fail bad-request }
        set now [tacky::clock milliseconds]
        set recent [lmap t [dict getdef $ClaimsBy $asker {}] { if {$now - $t >= 60000} continue; set t }]
        set ClaimsAll [lmap t $ClaimsAll { if {$now - $t >= 60000} continue; set t }]
        set own [$self OwnDevice]
        set me [$self OwnMxid]
        set ns $::tacky::xmpp::client::matrix::NSM
        set open [$self LiveOpen $now]
        set who [AskerKey $asker]
        set theirs [llength [lsearch -all -index 1 [dict values $open] $who]]
        set kids {}
        set n 0
        foreach k [xsearch $claim key] {
            if {[incr n] > 8} break
            set d [xsearch $k -get @device]
            if {$d ne $own} {
                lappend kids [j missing -device $d]
                continue
            }
            set fresh ""
            if {!$Uploading && [llength $recent] < $::tacky::xmpp::client::matrix::CLAIM_PER_MIN
                    && [llength $ClaimsAll] < $::tacky::xmpp::client::matrix::CLAIM_ALL_PER_MIN
                    && $theirs < $::tacky::xmpp::client::matrix::CLAIM_OPEN_EACH
                    && [dict size $open] < $::tacky::xmpp::client::matrix::CLAIM_OPEN
                    && ![llength [::tacky::olm account one_time_keys $Acc]]} {
                ::tacky::olm account generate_one_time_keys $Acc 1
                set otks [::tacky::xmpp::matrix::one_time_keys_json $Acc $me $own]
                set ids [::tacky::xmpp::matrix::jkeys $otks]
                set ops {}
                if {[llength $ids] == 1} {
                    set obj [::tacky::xmpp::matrix::jget $otks [lindex $ids 0]]
                    set fresh [list [lindex $ids 0] [::tacky::xmpp::matrix::jtext $obj]]
                    dict set open [::tacky::xmpp::matrix::jval $obj key] [list $now $who]
                    incr theirs
                    lappend ops [$self PutOp live $open]
                }
                ::tacky::olm account mark_published $Acc
                $store commit [list [$self AccountOp] {*}$ops]
                lappend recent $now
                lappend ClaimsAll $now
            }
            if {$fresh ne ""} {
                lappend kids [j key -device $own -id [lindex $fresh 0] -fallback 0 -body [lindex $fresh 1]]
                continue
            }
            set fb [::tacky::xmpp::matrix::jparse [$self FallbackText]]
            set id [lindex [::tacky::xmpp::matrix::jkeys $fb] 0]
            lappend kids [j key -device $own -id $id -fallback 1 \
                -body [::tacky::xmpp::matrix::jtext [::tacky::xmpp::matrix::jget $fb $id]]]
        }
        dict set ClaimsBy $asker $recent
        if {[dict size $ClaimsBy] > 256} {
            set ClaimsBy [dict filter $ClaimsBy script {k v} {
                expr {[llength $v] && $now - [lindex $v end] < 60000}
            }]
        }
        $client iq respond -for $stanza -payload [j claim -ns $ns { foreach kid $kids { j #as-is $kid } }]
    }

    # ---- rooms (megolm-0 §5) ----------------------------------------------------------

    # Whether a chat that is no gateway's is a room's: its chat (room?join),
    # a room the muc module knows, or a MUX room or channel as the mux
    # module learnt it: a channel's JID is never a 1:1 chat, joined as a
    # room or not (a voice channel's call names the channel's room,
    # megolm-0 §9).
    method IsRoomChat {chat} {
        set b [Bare $chat]
        expr {[string match {*\?join} $chat]
            || (![catch {$client muc IsKnown $b} known] && $known)
            || ([$client has mux] && ![catch {$client mux ChannelOf $b} ch] && $ch ne "")}
    }
    # The room id megolm-0 §5 gives such a chat, by its address alone
    # (NativeFacts says whether it can be a Megolm room, and of whom).
    method NativeRoomId {chat} {
        set b [Bare $chat]
        if {[$self IsRoomChat $chat]} { return [::tacky::xmpp::megolm::room_id $b] }
        ::tacky::xmpp::megolm::dm_room_id [$client bare] $b
    }

    # What a chat that is no gateway's is as a Megolm room:
    # {id ROOM direct 0|1 members {mxid join ...} reason WHY}; WHY "" when it
    # can be one, else anonymous_room, open_room, unknown_room (the room has
    # not said what it is), no_members (its member lists are not here yet),
    # no_user (a JID with no user id).
    method NativeFacts {chat} {
        set b [Bare $chat]
        set me [$self OwnMxid]
        set members [dict create]
        set reason ""
        if {![$self IsRoomChat $chat]} {
            set peer [$self MxidOfJid $b]
            set id [::tacky::xmpp::megolm::dm_room_id [$client bare] $b]
            if {$peer eq "" || $me eq "" || $id eq "" || [string first @ $b] < 0} {
                set reason no_user
            } else {
                $self NoteJid $peer $b
                dict set members $me join
                dict set members $peer join
            }
            return [dict create id $id direct 1 members $members reason $reason]
        }
        set id [::tacky::xmpp::megolm::room_id $b]
        # A MUX channel that requires megolm/0 is a Megolm room by its
        # mode, never by anyone's choice (megolm-0 §5.2), with the rotation
        # periods its item names.
        set channel 0
        set rotation ""
        if {[$client has mux] && ![catch {$client mux IsMegolmChannel $b} is] && $is} {
            set channel 1
            catch {set rotation [$client mux MegolmRotation $b]}
        }
        set p [dict create known 0]
        catch {set p [$client muc PrivacyOf $b]}
        if {$id eq ""} {
            set reason no_user
        } elseif {[$client has mux] && ![catch {$client mux IsClearChannel $b} is] && $is} {
            # A MUX channel in the clear: one channel, one mode.
            set reason clear_channel
        } elseif {![dict get $p known]} {
            set reason unknown_room
        } elseif {![dict get $p non_anonymous]} {
            set reason anonymous_room
        } elseif {![dict get $p members_only]} {
            set reason open_room
        } else {
            set ml [dict create list none members {}]
            catch {set ml [$client muc MemberList $b]}
            if {[dict get $ml list] in {none pending}} { set reason no_members }
            dict for {jid affil} [dict get $ml members] {
                if {$affil ni {owner admin member} || [catch {jid norm [jid bare $jid]} mb] || $mb eq $b} continue
                set m [$self MxidOfJid $mb]
                if {$m eq ""} continue
                $self NoteJid $m $mb
                dict set members $m join
            }
            if {$me ne ""} { dict set members $me join }
        }
        dict create id $id direct 0 members $members reason $reason channel $channel rotation $rotation
    }

    # The chat's room row as its facts are now (made when ON, or when it is
    # there already): the room id, or "" with no row.
    method TakeNative {chat {on 0}} {
        set b [Bare $chat]
        set f [$self NativeFacts $chat]
        set id [dict get $f id]
        if {$id eq "" || [dict get $f reason] eq "no_user"} { return "" }
        set old [$self Get room/$id]
        if {[dict getdef $f channel 0]} { set on 1 }
        if {$old eq "" && !$on} { return "" }
        if {$old ne "" && [dict getdef $old jid ""] ni [list "" $b]} { return "" }
        set r $old
        set members [dict get $f members]
        if {[dict get $f reason] ne "" && $old ne ""} {
            # A room that does not say who its members are just now keeps
            # the ones we knew (never fewer on no answer).
            set members [dict getdef $old members {}]
        }
        foreach {k v} [list jid $b native 1 direct [dict get $f direct] members $members] {
            dict set r $k $v
        }
        if {$on} {
            dict set r encrypted 1
            dict set r algorithm $::tacky::xmpp::client::matrix::MEGOLM
        }
        foreach k {encrypted algorithm rotation_period_ms rotation_period_msgs} {
            if {![dict exists $r $k]} { dict set r $k [expr {$k eq "encrypted" ? 0 : ""}] }
        }
        set rot [dict getdef $f rotation ""]
        if {$rot ne ""} {
            dict set r rotation_period_ms [dict getdef $rot ms ""]
            dict set r rotation_period_msgs [dict getdef $rot msgs ""]
        }
        if {$r ne $old} { $self Put room/$id $r }
        dict set JidRoom $b $id
        if {$old ne "" && [dict getdef $old members {}] ne $members} {
            $self MembersMoved $id [dict getdef $old members {}] $members
        }
        if {[dict getdef $old encrypted 0] != [dict get $r encrypted]} {
            $self EmitState $b
            if {[dict get $r encrypted]} {
                $self OneMode $chat
                $self WantLists
            }
        }
        return $id
    }

    # A Megolm event F opened in CHAT, a chat between XMPP accounts (ROOM
    # its room id): the chat turns Megolm, unless it is already, or OMEMO is
    # on there (megolm-0 §5.1). A received event never takes a chat out of
    # OMEMO: anyone who can send as a member (the member's server, whoever
    # holds the password) could otherwise end a verified OMEMO chat with no
    # word from the user. The event was read all the same; the chat's row
    # notes the offer (`offer`, MatrixChatState.megolm_offer) and the host
    # hears <MegolmOffer> once, for the user to switch (set_encrypted). A MUX
    # channel's mode is its item's (§5.2), never an event's.
    method NativeOpened {chat room f} {
        if {[$self IsMegolm $chat]} return
        set b [Bare $chat]
        if {[$client has mux] && ![catch {$client mux ChannelOf $b} ch] && $ch ne ""} {
            if {![catch {$client mux IsMegolmChannel $b} is] && $is} { $self TakeNative $chat 1 }
            return
        }
        if {![$self OmemoOn $chat]} {
            $self TakeNative $chat 1
            return
        }
        if {$room eq ""} { set room [dict getdef $JidRoom $b ""] }
        set r [expr {$room eq "" ? "" : [$self Get room/$room]}]
        if {$r eq "" || [dict getdef $r offer 0]} return
        dict set r offer 1
        $self Put room/$room $r
        set sender [dict getdef $f sender ""]
        set sj [if {$sender ne ""} {$self JidOf $sender}]
        jlog inform "matrix: a Megolm event in $b, whose OMEMO is on; the chat stays OMEMO"
        $client emit matrix <MegolmOffer> -jid $b -sender $sj
    }

    # 1 when a send to CHAT would go OMEMO (the user's switch, or the
    # default that follows the peer).
    method OmemoOn {chat} {
        if {![$client has omemo]} { return 0 }
        expr {![catch {$client omemo IsEnabled $chat} on] && $on}
    }

    # One chat, one mode (megolm-0 §5.1): the chat's OMEMO switch goes off
    # when Megolm goes on.
    method OneMode {chat} {
        if {![$client has omemo]} return
        if {[catch {$client omemo MegolmTookOver [Bare $chat]} err]} {
            jlog debug "matrix: OMEMO of $chat not switched off: $err"
        }
    }

    # 1 for a chat between XMPP accounts whose Megolm is on.
    method IsMegolm {chat} {
        if {$chat eq "" || [catch {Bare $chat} b] || [$self IsMatrix $chat]} { return 0 }
        set room [dict getdef $JidRoom $b ""]
        if {$room eq ""} {
            # A Megolm channel never written to or read yet: its mode says so.
            if {$Acc eq "" || ![$self Enabled] || ![$client has mux]
                    || [catch {$client mux IsMegolmChannel $b} is] || !$is} { return 0 }
            return [expr {[$self TakeNative $b?join 1] ne ""}]
        }
        set r [$self Get room/$room]
        expr {[dict getdef $r native 0] && [dict getdef $r encrypted 0]}
    }

    # RoomInfo's answer for a chat that is no gateway's.
    method NativeRoomInfo {chat cmd} {
        set id [$self TakeNative $chat]
        if {$id eq ""} { {*}$cmd missing; return }
        set f [$self NativeFacts $chat]
        if {[dict get $f reason] ne ""} {
            {*}$cmd error [dict get $f reason]
            return
        }
        $self NativeWaitDone $chat
        dict set Fresh $id [tacky::clock milliseconds]
        {*}$cmd ok $id
    }

    # The send JOB to CHAT, a room between XMPP accounts whose facts are not
    # in yet (WHY no_members: its member lists, asked at the join, not
    # answered; unknown_room: its disco#info not either), parked rather
    # than failed: a message written at once after the join (the first
    # words in a voice channel's chat, joined with the call running) is
    # sent once the muc module has them (OnMucMembers, OnMucRoomInfo, or a
    # look every NATIVE_RETRY_MS), the queue held behind it meanwhile.
    # NATIVE_WAIT_MS from the first send that waited it fails as before,
    # and so does each later one until the room's facts come. 1 parked, 0
    # when the time is up. In a room we mean to be in and are not (muc
    # OutForNow) the time starts with the join, or NATIVE_OUT_WAIT_MS after
    # the first send that waited.
    method NativeWait {chat job why} {
        set now [tacky::clock milliseconds]
        if {![dict exists $NativeWaits $chat]} {
            dict set NativeWaits $chat [dict create since $now first $now job "" timer ""]
        }
        set w [dict get $NativeWaits $chat]
        if {![catch {$client muc OutForNow [Bare $chat]} out] && $out
                && $now - [dict get $w first] < $::tacky::xmpp::client::matrix::NATIVE_OUT_WAIT_MS} {
            dict set w since $now
            catch {$client bookmarks JoinSoon [Bare $chat]}
        }
        if {$now - [dict get $w since] >= $::tacky::xmpp::client::matrix::NATIVE_WAIT_MS} {
            jlog warn "matrix: $chat did not say who its members are ($why) within\
                [expr {$::tacky::xmpp::client::matrix::NATIVE_WAIT_MS / 1000}] s; not sent"
            return 0
        }
        jlog debug "matrix: a send to $chat waits for the room ($why)"
        if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        dict set w job $job
        dict set w timer [tacky::clock after $::tacky::xmpp::client::matrix::NATIVE_RETRY_MS \
            [mymethod NativeWake $chat]]
        dict set NativeWaits $chat $w
        return 1
    }

    # The parked send of CHAT planned again (it parks again while the room
    # still has not said).
    method NativeWake {chat} {
        if {![dict exists $NativeWaits $chat]} return
        set w [dict get $NativeWaits $chat]
        if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        set job [dict get $w job]
        dict set w job ""
        dict set w timer ""
        dict set NativeWaits $chat $w
        if {$job eq "" || !$Live} return
        $self Plan $chat $job
    }

    # CHAT's facts are in: the next wait starts afresh.
    method NativeWaitDone {chat} {
        if {![dict exists $NativeWaits $chat]} return
        set w [dict get $NativeWaits $chat]
        if {[dict get $w job] ne ""} return
        if {[dict get $w timer] ne ""} { tacky::clock after cancel [dict get $w timer] }
        dict unset NativeWaits $chat
    }

    # The muc module heard from room JID (its member lists, its
    # disco#info): its parked sends planned again.
    method NativeRoomHeard {jid} {
        if {![dict size $NativeWaits] || [catch {Bare $jid} b]} return
        foreach chat [dict keys $NativeWaits] {
            if {[Bare $chat] eq $b} { $self Later NativeWake $chat }
        }
    }

    method OnMucRoomInfo {args} { $self NativeRoomHeard [dict getdef $args -jid ""] }

    # A room's members changed (muc MemberList): the row follows, and a
    # member gone rotates (MembersMoved).
    method OnMucMembers {args} {
        set jid [dict getdef $args -jid ""]
        $self NativeRoomHeard $jid
        if {$jid eq "" || [catch {Bare $jid} b] || (![$self IsMegolm $b?join] && [$self RoomOf $b] eq "")} return
        if {![$self IsMatrix $b]} { $self TakeNative $b?join }
    }

    # set_encrypted on a chat between XMPP accounts: on once it can be a
    # room and every other member has a device (their nodes read first).
    method NativeSetEncrypted {chat cmd} {
        set f [$self NativeFacts $chat]
        if {[dict get $f reason] ne ""} { {*}$cmd error [dict get $f reason]; return }
        set others [lmap m [dict keys [dict get $f members]] { if {$m eq [$self OwnMxid]} continue; set m }]
        if {![llength $others]} { {*}$cmd error no_devices; return }
        $self Query [dict keys [dict get $f members]] [mymethod OnNativeSetQueried $chat $others $cmd]
    }

    method OnNativeSetQueried {chat others cmd ok} {
        foreach m $others {
            if {![llength [$self DevicesOf $m]]} { {*}$cmd error no_devices; return }
        }
        set id [$self TakeNative $chat 1]
        if {$id eq ""} { {*}$cmd error no_user; return }
        {*}$cmd ok $id
    }

    # The real JID the room itself showed for the occupant who wrote STANZA,
    # "" for none.
    method ShownJid {stanza chat} {
        $self ShownAs $chat [jid resource [xsearch $stanza -get @from]] \
            [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
    }
    method ShownAs {chat nick occ} {
        set room [Bare $chat]
        set real ""
        if {$occ ne ""} { catch {set real [$client muc OccupantJid $room $occ]} }
        if {$real eq ""} { catch {set real [$client muc RealJid $room $nick]} }
        return $real
    }

    # The user id of who wrote a native stanza: ours for our own copy, a 1:1
    # peer's by its JID, a room occupant's by the real JID the room shows
    # for it (in the stanza, among the occupants, or by its occupant id).
    method NativeAuthor {stanza chat} {
        set from [xsearch $stanza -get @from]
        if {[xsearch $stanza -get @type] ne "groupchat"} {
            if {[catch {jid norm [jid bare $from]} fb]} { return "" }
            return [$self MxidOfJid $fb]
        }
        # The room's own word first: the occupant list, which the room's
        # presence set (the occupant id's real JID, the room's stamp that
        # outlives a nick, then the nick's). The stanza's <x muc#user><item
        # jid/> only after them (an archived message whose author left): it
        # is what the sender wrote unless the room strips it, and taken
        # first it let a member show another member's genuine event under
        # its own nick (FR13 C6; what is left of that, RowFp).
        set real [$self ShownJid $stanza $chat]
        if {$real eq ""} { set real [xsearch $stanza x -ns http://jabber.org/protocol/muc#user item -get @jid] }
        if {$real eq "" || [catch {jid norm [jid bare $real]} rb]} { return "" }
        $self MxidOfJid $rb
    }

    # The facts of an event between XMPP accounts, which nothing in the
    # stanza names (megolm-0 §5, §6): its id "$" and the origin-id OID, its
    # room the chat's own, its sender whoever the stanza is from; "" when
    # the chat is no room or OID no id.
    method NativeFill {stanza chat f oid} {
        set room [$self NativeRoomId $chat]
        set evid [::tacky::xmpp::megolm::event_id $oid]
        if {$room eq "" || $evid eq ""} { return "" }
        dict set f id $evid
        dict set f room $room
        dict set f sender [if {[$self OwnStanza $stanza]} {$self OwnMxid} else {$self NativeAuthor $stanza $chat}]
        dict set f native 1
        dict set f oid $oid
        dict set f redacts ""
        return $f
    }

    # Whether a native event's plaintext names the stanza it rode on
    # (megolm-0 §6: a ciphertext put under another id is not that event);
    # 1 for an event that is none.
    method NativeIdOk {f plain} {
        if {![dict getdef $f native 0]} { return 1 }
        expr {[::tacky::xmpp::matrix::jval $plain content net.process-one.xmpp-id] eq [dict get $f oid]}
    }

    # Our event is on the wire in a chat no gateway serves: what a gateway's
    # <sent/> does, with the id megolm-0 §6 gives it.
    method NativeSent {chat oid} {
        set room [dict getdef $JidRoom [Bare $chat] ""]
        $self OnSent [j message { j sent -ns $::tacky::xmpp::client::matrix::NS -id $oid \
            -event [::tacky::xmpp::megolm::event_id $oid] -room $room }]
    }

    # ---- the OMEMO binding (megolm-0 §8.3) ----------------------------------------------

    # Our binding {device sig ed_sig}, "" without an OMEMO identity.
    method OwnBinding {} {
        if {![$client has omemo] || $Acc eq ""} { return "" }
        set bare [$client bare]
        set id [::tacky::olm account identity $Acc]
        set idkey ""
        set s ""
        catch {set idkey [$client omemo MegolmIdentity]}
        # OMEMO not up yet (its keys load after ours at a connect): the
        # binding made before stands until it can be judged again.
        if {$idkey eq ""} { return [dict remove [$self A omemo_bind {}] mark] }
        # XEdDSA signs with fresh randomness: the binding made once is kept
        # while it names this device, this OMEMO device and its identity
        # (the item must not change at every connect).
        set mark [binary encode hex [::tacky::crypto::digest sha-256 \
            "[$self OwnDevice]\x00[$client omemo VoiceDevice]\x00$idkey"]]
        set kept [$self A omemo_bind {}]
        if {[dict getdef $kept mark ""] eq $mark} { return [dict remove $kept mark] }
        catch {set s [$client omemo VoiceSign [::tacky::xmpp::megolm::binding_omemo_bytes $bare \
            [$self OwnDevice] [dict get $id ed25519]]]}
        if {$s eq ""} { return "" }
        if {[catch {::tacky::olm account sign $Acc [::tacky::xmpp::megolm::binding_ed_bytes $bare \
                        [dict get $s device] $idkey]} edSig]} {
            jlog debug "matrix: no OMEMO binding: $edSig"
            return ""
        }
        set b [dict create device [dict get $s device] sig [binary encode base64 [dict get $s sig]] ed_sig $edSig]
        $self SetA omemo_bind [dict replace $b mark $mark]
        return $b
    }

    # The bindings of MXID's devices judged (BindingOf), their rows told
    # when a verdict changed a trust.
    method BindingsOf {mxid} {
        foreach {dev d} [$self DevicesOf $mxid] { $self BindingOf $mxid $dev }
    }

    # {OMEMO_DEVICE ITS_TRUST ITS_VERIFIED} of the OMEMO device that DEV's
    # binding, checked both ways, names; {} for none, or one whose key is not
    # here.
    method BoundTo {mxid dev} {
        set bind [dict getdef [$self Get devx/$mxid/$dev] omemo {}]
        set d [$self Get device/$mxid/$dev]
        set jid [$self JidOf $mxid]
        set od [dict getdef $bind device ""]
        if {$d eq "" || $jid eq "" || ![$client has omemo] || ![string is wideinteger -strict $od] || $od <= 0
                || [catch {$client omemo MegolmIdentityOf $jid $od} idkey] || $idkey eq ""
                || [catch {
            ::tacky::olm verify [dict get $d ed25519] \
                [::tacky::xmpp::megolm::binding_ed_bytes $jid $od $idkey] [dict get $bind ed_sig]
            set v [$client omemo VoiceVouch $jid $od [::tacky::xmpp::megolm::binding_omemo_bytes $jid \
                $dev [dict get $d ed25519]] [binary decode base64 [dict get $bind sig]]]
        }] || [dict get $v verify] ne "ok"} { return {} }
        list $od [dict getdef $v trust ""] [dict getdef $v verified 0]
    }

    # The OMEMO key that device DEV's binding waited for was asked for.
    method BindingHeard {mxid dev} {
        $self BindingsOf $mxid
        if {[$self Has device/$mxid/$dev] && [dict get [$self BindingOf $mxid $dev] bound]} { $self MembersTold $mxid }
    }

    # Device DEV's binding checked both ways and, when it holds, one trust
    # decision made of the two: {omemo_device N bound 0|1}.
    method BindingOf {mxid dev} {
        set none [dict create omemo_device 0 bound 0]
        set bind [dict getdef [$self Get devx/$mxid/$dev] omemo {}]
        set d [$self Get device/$mxid/$dev]
        set jid [$self JidOf $mxid]
        if {$bind eq "" || $d eq "" || $jid eq "" || ![$client has omemo]} { return $none }
        set od [dict getdef $bind device ""]
        if {![string is wideinteger -strict $od] || $od <= 0} { return $none }
        set unbound [dict create omemo_device $od bound 0]
        set idkey ""
        catch {set idkey [$client omemo MegolmIdentityOf $jid $od]}
        if {$idkey eq ""} {
            # Its OMEMO key is not here: asked (at most once a minute), and
            # the binding judged again when it came.
            catch {$client omemo VoiceVouch $jid $od "" "" [mymethod BindingHeard $mxid $dev]}
            return $unbound
        }
        if {[catch {
            ::tacky::olm verify [dict get $d ed25519] \
                [::tacky::xmpp::megolm::binding_ed_bytes $jid $od $idkey] [dict get $bind ed_sig]
            set v [$client omemo VoiceVouch $jid $od [::tacky::xmpp::megolm::binding_omemo_bytes $jid \
                $dev [dict get $d ed25519]] [binary decode base64 [dict get $bind sig]]]
        } err]} {
            jlog inform "matrix: the OMEMO binding of $mxid $dev does not hold: $err"
            return $unbound
        }
        if {[dict get $v verify] ne "ok"} { return $unbound }
        # One decision: a verified OMEMO device verifies this one; blocked
        # crosses both ways; this one verified (a SAS, a chain) verifies
        # the OMEMO device; a tap (`manual`) does too for a contact's, never
        # for one of the account's own, which only a comparison trusts
        # (OWN_VERIFY, since 1.4.0: MegolmVerified's COMPARED).
        set trust [dict get $d trust]
        set otrust [dict getdef $v trust ""]
        if {$otrust in {untrusted compromised} && $trust ne "blocked"} {
            $self SetTrust $mxid $dev blocked omemo
        } elseif {[dict getdef $v verified 0] && $trust eq "unverified"} {
            $self SetTrust $mxid $dev verified omemo
        } elseif {$trust eq "verified" && ![dict getdef $v verified 0] && [dict get $d verified_by] ne "omemo"} {
            catch {$client omemo MegolmVerified $jid $od [expr {[dict get $d verified_by] in {sas master}}]}
        } elseif {$trust eq "blocked" && [dict get $d verified_by] eq "user"} {
            catch {$client omemo MegolmBlocked $jid $od}
        } elseif {$trust eq "verified" && [dict get $d verified_by] eq "omemo" && ![dict getdef $v verified 0]} {
            $self SetTrust $mxid $dev unverified ""
        }
        dict create omemo_device $od bound 1
    }

    # A device's trust set, and told (<DeviceTrust>, <Members>, <State>).
    method SetTrust {mxid dev trust by} {
        set d [$self Get device/$mxid/$dev]
        if {$d eq "" || ([dict get $d trust] eq $trust && [dict get $d verified_by] eq $by)} return
        dict set d trust $trust
        dict set d verified_by $by
        $self Put device/$mxid/$dev $d
        if {$trust eq "blocked"} { $self DevicesChangedFor $mxid }
        $self TrustTold $mxid $dev $trust
    }

    method TrustTold {mxid dev trust} {
        $client emit matrix <DeviceTrust> -mxid $mxid -device $dev -trust $trust
        foreach room [$self RoomsOf $mxid] {
            set jid [dict getdef [$self Get room/$room] jid ""]
            if {$jid eq ""} continue
            $client emit matrix <Members> -jid $jid
            $self EmitState $jid
        }
    }

    # OMEMO's trust of a device changed (omemo.tcl): the binding judged again.
    method OnOmemoTrust {jid} {
        if {[catch {jid norm [jid bare $jid]} b]} return
        set m [$self MxidOfJid $b]
        if {$m ne "" && [$self JidOf $m] eq $b} { $self BindingsOf $m }
    }

    # ---- for a call's keys (megolm-0 §9; muxvoice.tcl) -------------------------------

    # The Megolm room id of a chat ("" for none): a gateway chat's own, a
    # chat's between XMPP accounts as megolm-0 §5 computes it. A MUX
    # channel's bare JID is the channel's room (NativeFacts), as is its
    # room?join chat.
    method RoomIdOf {chat} {
        if {[$self IsMatrix $chat]} { return [$self RoomOf $chat] }
        $self NativeRoomId $chat
    }

    # The device a full JID is (megolm-0 §1.2's strong rule): CMD hears
    # {mxid M device D trust T}, or {} when that JID is no published device
    # of its account. The account's node is read when it is not here.
    method ResolveDevice {full cmd} {
        if {[catch {jid norm $full} f] || [jid resource $f] eq ""} { {*}$cmd {}; return }
        set b [jid norm [jid bare $f]]
        set m [$self MxidOfJid $b]
        if {$m eq "" || [$self IsMatrix $b]} { {*}$cmd {}; return }
        $self NoteJid $m $b
        set hit [$self DeviceAt $m $f]
        set u [$self Get user/$m]
        if {$hit ne "" || ($u ne "" && [tacky::clock milliseconds] - [dict getdef $u fetched_at 0] < 60000)} {
            {*}$cmd $hit
            return
        }
        $self QueryNative $m [mymethod OnResolveQueried $m $f $cmd]
    }

    method OnResolveQueried {m f cmd ok} { {*}$cmd [$self DeviceAt $m $f] }

    method DeviceAt {m full} {
        foreach {dev d} [$self DevicesOf $m] {
            if {[::tacky::xmpp::megolm::bound_to $full $dev [dict get $d ed25519]]} {
                return [dict create mxid $m device $dev trust [dict get $d trust]]
            }
        }
        return ""
    }

    # A call's key content Olm-encrypted to DEVS, a flat list {mxid device
    # mxid device ...}; CMD hears two lists, SendOlm's: UNREACHED (the
    # devices with no Olm session to reach them by) and FAILED (those whose
    # <to-device/> was refused), each a flat {mxid device ...}.
    method SendCallKey {devs room content cmd} {
        $self SendOlm $devs io.element.call.encryption_keys $content $cmd
    }

    # The user id of bare JID whose devices may be bound to its OMEMO
    # devices, 0 when none can be: the same for all of them.
    method MayBind {jid} {
        if {![$self Enabled] || [catch {jid norm [jid bare $jid]} b]} { return 0 }
        set m [$self MxidOfJid $b]
        if {$m eq "" || [$self JidOf $m] ne $b} { return 0 }
        return $m
    }

    # The device of bare JID's account bound to its OMEMO device OD ("" for
    # none): for omemo.tcl's rows.
    method BoundMegolm {jid od} {
        set m [$self MayBind $jid]
        if {$m eq "0"} { return "" }
        foreach k [lsort [dict keys [dict getdef $Bind "$m $od" {}]]] {
            set dev [lindex [split $k /] end]
            if {[dict get [$self BindingOf $m $dev] bound]} { return $dev }
        }
        return ""
    }

    method OnOmemoReady {args} { $self Later PublishDevice }

    method OnOmemoTrustEvent {args} { $self OnOmemoTrust [dict getdef $args -jid ""] }

    # The user id of the device whose Ed25519 key is ED ("" for none here).
    # (A row's sender_fp may say it is only claimed, RowFp.)
    method MxidOfEd {ed} {
        if {[string match claimed:* $ed]} { set ed [string range $ed 8 end] }
        foreach k [lrange [lsort [dict keys [dict getdef $Ed $ed {}]]] 0 0] {
            return [join [lrange [split $k /] 1 end-1] /]
        }
        return ""
    }

    # =====================================================================
    # Wire methods
    # =====================================================================

    tackymethod state {args} {
        set jid [dict get $args -jid]
        $self NeedJid $jid
        set room [$self RoomOf $jid]
        set r [expr {$room eq "" ? "" : [$self Get room/$room]}]
        set members {}
        set reason ""
        set gw [$self IsMatrix $jid]
        if {!$gw && [$self Enabled] && $Acc ne ""} {
            # A chat between XMPP accounts: who it would be shared with now,
            # their nodes read meanwhile (a <Members> follows what they say).
            set nf [$self NativeFacts $jid]
            set reason [dict get $nf reason]
            if {$r eq ""} {
                set room [dict get $nf id]
                set r [dict create direct [dict get $nf direct] members [dict get $nf members] native 1]
            }
            set stale {}
            set now [tacky::clock milliseconds]
            foreach m [Members $r] {
                set u [$self Get user/$m]
                if {$u eq "" || $now - [dict getdef $u fetched_at 0] > $::tacky::xmpp::client::matrix::QUERY_MAX_AGE_MS} {
                    lappend stale $m
                }
            }
            if {$Live && [llength $stale]} { $self Query $stale [mymethod OnStateQueried [Bare $jid]] }
            if {$reason eq ""} {
                foreach m [Members $r] {
                    if {$m ne [$self OwnMxid] && ![llength [$self DevicesOf $m]]} { set reason no_devices }
                }
            }
        }
        if {$r ne ""} { foreach m [Members $r] { lappend members [$self MemberView $m] } }
        set own [$self Get device/[$self OwnMxid]/[$self OwnDevice]]
        dict create jid [Bare $jid] room_id $room \
            encrypted [expr {$r ne "" && [dict getdef $r encrypted 0]}] \
            algorithm [if {$r ne ""} {dict getdef $r algorithm ""}] \
            direct [expr {$r eq "" ? ![RoomShaped [Bare $jid]] : [dict getdef $r direct 0]}] \
            members $members own_device [$self OwnDevice] \
            own_verified [expr {$own ne "" && [dict get $own signed_by_ssk]}] \
            attention [expr {$room eq "" || ![$self Has room/$room] ? 0 : [$self Attention $room]}] \
            gateway $gw can_encrypt [expr {!$gw && $reason eq ""}] reason $reason \
            megolm_offer [expr {!$gw && $r ne "" && [dict getdef $r offer 0] && ![dict getdef $r encrypted 0]}]
    }

    method OnStateQueried {jid ok} { $client emit matrix <Members> -jid $jid }

    tackymethod set_encrypted {args} {
        set jid [dict get $args -jid]
        $self NeedJid $jid
        if {![$self IsMatrix $jid]} {
            if {![$self Enabled] || $Acc eq ""} {
                return -code error -errorcode {MATRIX NOT_READY} "Megolm is off for this account"
            }
            set f [$self NativeFacts $jid]
            if {[dict getdef $f channel 0]} {
                $self TakeNative $jid 1
                return ""
            }
            if {[dict get $f reason] ne ""} {
                return -code error -errorcode [list MATRIX [string toupper [dict get $f reason]]] \
                    "$jid cannot be a Megolm chat: [dict get $f reason]"
            }
            $self NativeSetEncrypted $jid [mymethod OnSetEncrypted $jid]
            return ""
        }
        $self SetEncryption $jid [mymethod OnSetEncrypted $jid]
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
        set room [$self RoomOf $jid]
        if {$room eq "" || ![$self Has room/$room]} {
            if {[$self IsMatrix $jid] || $Acc eq ""} { return {} }
            return [lmap m [dict keys [dict get [$self NativeFacts $jid] members]] { $self MemberView $m }]
        }
        lmap m [Members [$self Get room/$room]] { $self MemberView $m }
    }

    tackymethod devices {args} {
        set mxid [dict get $args -mxid]
        set out {}
        foreach {dev d} [$self DevicesOf $mxid] { lappend out [$self DeviceView $mxid $dev $d] }
        # The devices its node no longer lists, as they were last known.
        foreach k [$self Keys devgone/$mxid/*] {
            set g [$self Get $k]
            lappend out [dict create mxid $mxid device_id [lindex [split $k /] end] name "" \
                ed25519 [dict getdef $g ed25519 ""] curve25519 [dict getdef $g curve25519 ""] \
                trust [dict getdef $g trust unverified] signed_by_ssk 0 \
                first_seen [dict getdef $g first_seen 0] last_used [dict getdef $g last_used 0] \
                omemo_device 0 bound 0 gone 1]
        }
        return $out
    }

    # A notify: no reply (the schema's kind notify).
    method trust {args} {
        set mxid [dict get $args -mxid]
        set dev [dict get $args -device]
        set t [dict get $args -trust]
        if {$t ni {verified unverified blocked}} {
            return -code error -errorcode {MATRIX ARG} "trust is verified, unverified or blocked"
        }
        set d [$self Get device/$mxid/$dev]
        if {$d eq ""} { return -code error -errorcode {MATRIX NO_DEVICE} "no device $dev of $mxid" }
        dict set d trust $t
        dict set d verified_by [expr {$t eq "verified" ? "manual" : ($t eq "blocked" ? "user" : "")}]
        dict set d attention 0
        $self Put device/$mxid/$dev $d
        # A device blocked no longer reads what follows: the sessions it had
        # rotate.
        if {$t eq "blocked"} { $self DevicesChangedFor $mxid }
        # The bound OMEMO device follows the user's word (megolm-0 §8.3):
        # what it was decided to be is taken back first, or its own verdict
        # would undo the word given here.
        if {$t ne "blocked" && [set od [lindex [$self BoundTo $mxid $dev] 0]] ne ""} {
            catch {$client omemo MegolmUndecided [$self JidOf $mxid] $od [expr {$t eq "verified"}]}
        }
        $self BindingOf $mxid $dev
        # Told as it stands: a device whose OMEMO key changed stays blocked.
        $self TrustTold $mxid $dev [dict get [$self Get device/$mxid/$dev] trust]
        return
    }

    tackymethod verify_user {args} {
        set mxid [dict get $args -mxid]
        set dev [dict getdef $args -device ""]
        set now [tacky::clock milliseconds]
        set us [dict create user [$self OwnMxid] device [$self OwnDevice]]
        if {$dev ne ""} {
            # Their keys asked meanwhile: the MACs are checked against them.
            if {![$self Has device/$mxid/$dev]} { $self Query [list $mxid] [myproc Ignore] }
            set txn [::tacky::xmpp::matrix::txn_id]
            set s [::tacky::xmpp::matrix::sas new requester to_device $txn $us \
                [dict create user $mxid device $dev] $now]
            dict set Sas $txn [dict create key $txn s $s mxid $mxid chat "" applied 0]
            $self SasStep $txn [::tacky::xmpp::matrix::sas request $s]
            return [$self SasView $txn]
        }
        # In the DM with them.
        set chat ""
        foreach k [$self Keys room/*] {
            set r [$self Get $k]
            if {[dict getdef $r direct 0] && [dict getdef $r encrypted 0]
                    && [dict exists [dict getdef $r members {}] $mxid]} {
                set chat [dict get $r jid]
                break
            }
        }
        if {$chat eq "" && [$self IsNativeUser $mxid]} {
            # An XMPP account with no Megolm chat between us: to its device
            # that is here now, else the one last heard of (megolm-0 §8.1).
            set pick ""
            set best -1
            foreach {dv d} [$self DevicesOf $mxid] {
                if {[dict get $d trust] eq "blocked"} continue
                set score [expr {[dict getdef $d last_used 0] / 1000 + ([$self FullJidOf $mxid $dv] ne "" ? 4000000000000 : 0)}]
                if {$score > $best} { set best $score; set pick $dv }
            }
            if {$pick eq ""} {
                return -code error -errorcode {MATRIX NO_DEVICE} "$mxid has no device to verify"
            }
            return [$self verify_user -mxid $mxid -device $pick]
        }
        if {$chat eq ""} {
            return -code error -errorcode {MATRIX NO_CHAT} "no direct chat with $mxid"
        }
        set key [::tacky::xmpp::matrix::txn_id]
        set s [::tacky::xmpp::matrix::sas new requester room "" $us [dict create user $mxid device ""] $now]
        dict set Sas $key [dict create key $key s $s mxid $mxid chat $chat applied 0]
        $self SasStep $key [::tacky::xmpp::matrix::sas request $s]
        return [$self SasView $key]
    }

    method SasOr {txn} {
        if {![dict exists $Sas $txn]} {
            return -code error -errorcode {MATRIX NO_SAS} "no verification $txn"
        }
        dict get $Sas $txn s
    }

    tackymethod sas_accept {args} {
        set txn [dict get $args -txn]
        set s [$self SasOr $txn]
        $self SasStep $txn [::tacky::xmpp::matrix::sas ready $s]
        return ""
    }

    tackymethod sas_match {args} {
        set txn [dict get $args -txn]
        set s [$self SasOr $txn]
        set e [dict get $Sas $txn]
        set theirs [$self TheirSasKeys [dict get $e mxid] [dict get $s them device]]
        $self SasStep $txn [::tacky::xmpp::matrix::sas mac $s [$self OurSasKeys] $theirs]
        return ""
    }

    tackymethod sas_mismatch {args} {
        set txn [dict get $args -txn]
        set s [$self SasOr $txn]
        $self SasStep $txn [::tacky::xmpp::matrix::sas cancel $s m.mismatched_sas "the emoji did not match"]
        return ""
    }

    tackymethod sas_cancel {args} {
        set txn [dict get $args -txn]
        set s [$self SasOr $txn]
        $self SasStep $txn [::tacky::xmpp::matrix::sas cancel $s m.user "cancelled by the user"]
        return ""
    }

    tackymethod own_keys {args} {
        set ed ""
        set curve ""
        if {$Acc ne ""} {
            set id [::tacky::olm account identity $Acc]
            set ed [dict get $id ed25519]
            set curve [dict get $id curve25519]
        }
        set own [$self Get device/[$self OwnMxid]/[$self OwnDevice]]
        set pub [$self XsignPublic]
        dict create mxid [$self OwnMxid] device_id [$self OwnDevice] ed25519 $ed curve25519 $curve \
            cross_signing_ready [expr {[llength $pub] > 0 && $own ne "" && [dict get $own signed_by_ssk]}] \
            cross_signing [$self XsignState] \
            master_key [dict getdef $pub master ""]
    }

    tackymethod reset_cross_signing {args} {
        if {$Acc eq "" || [$self OwnDevice] eq ""} {
            return -code error -errorcode {MATRIX NOT_READY} "this device has no keys yet"
        }
        set xs [::tacky::xmpp::matrix::xsign_new]
        dict set xs ts [tacky::clock microseconds]
        $self Put xsign $xs
        $self XsignHere
        # Our verifications of others, signed again with the new key.
        set ops {}
        foreach k [$self Keys xsign_verified/*] {
            set v [$self Get $k]
            set mxid [string range $k 15 end]
            set mj [dict getdef [$self Get user/$mxid] master_json ""]
            if {$mj ne ""} {
                catch {dict set v signed [::tacky::xmpp::matrix::jtext [::tacky::xmpp::matrix::sign_master \
                    $xs [$self OwnMxid] [::tacky::xmpp::matrix::jparse $mj]]]}
            }
            dict set v ts [tacky::clock microseconds]
            lappend ops [$self PutOp $k $v]
        }
        $store commit $ops
        $self SecretsChanged
        foreach k [$self Keys xsign_verified/*] { $self VerifiedChanged [string range $k 15 end] }
        $self UploadSigning
        $self XsignTell
        return ""
    }

    tackymethod request_keys {args} {
        set jid [dict get $args -jid]
        $self NeedJid $jid
        set room [$self RoomOf $jid]
        if {$room eq ""} { return "" }
        foreach k [$self Keys pending/$room/*] {
            $self MaybeRequest $room [string range $k [string length pending/$room/] end] 1
        }
        return ""
    }

    # The server-side key backup's (matrixbackup.tcl).
    tackymethod backup_status {args} { $Backup Status }
    tackymethod backup_enable {args} { $Backup Enable }
    tackymethod backup_disable {args} { $Backup Disable }
    tackymethod backup_recovery_key {args} { $Backup RecoveryKey }
    tackymethod backup_restore {args} { $Backup RestoreVerb [dict getdef $args -recovery_key ""] }

    tackymethod pull {args} {
        set jid [dict getdef $args -jid ""]
        switch -- [dict get $args -event] {
            State { if {$jid ne ""} { $self EmitState [Bare $jid] } }
            Members { if {$jid ne ""} { $client emit matrix <Members> -jid [Bare $jid] } }
            Sas { dict for {k e} $Sas { $self EmitSas $k } }
            default {
                return -code error -errorcode {MATRIX ARG} "pull: State, Sas or Members"
            }
        }
        return ""
    }
}
