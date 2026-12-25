# Peer-to-peer file transfer: XEP-0234 Jingle File Transfer over a WebRTC
# data channel (XEP-0343 as Conversations speaks it), then SOCKS5
# bytestreams (XEP-0260 over XEP-0065: direct candidates and the server's
# proxy; the section "SOCKS5 Bytestreams" below, the mechanics in s5b.tcl),
# with in-band bytestreams (XEP-0261 over XEP-0047) as the floor; the
# account's order of the three is `set_transports`'. JINGLE-FT.md is the
# contract.
#
# Hosts never talk to this module: `message send_file` decides when a file
# goes direct (message.tcl, DirectTarget: a one-to-one chat with a contact,
# to the device `target` names -- XEP-0234 and a transport we share, and in
# an OMEMO chat JET too (CanJet); never a room, an occupant, oneself or a
# stranger) and calls `send` here; an offer that
# arrives becomes a message row (message.tcl, insert_p2p_offer) and a transfer
# of the file module, whose `file <Update>` events, `file accept` and `file
# decline` are the host's whole view of it. `-transport p2p|socks5|ibb`, `-peer`
# and `-message` (the row's timestamp) on those events say which row a
# transfer belongs to.
#
# The announcement (message.tcl SendAnnouncement, once `send`'s -command
# hears `ok`): the row's own message, so history, carbons, the archive
# and the peer's other devices know a file was sent -- XEP-0447 with
# XEP-0446 metadata, the thumbnail's bytes, and as its one source the
# session, XEP-0358's <jinglepub from=OUR-FULL-JID id=SID><description
# xmlns=file-transfer:5/></jinglepub>; the fallback body says a file was
# offered directly. Inside the OMEMO 2 envelope in an encrypted chat; to a
# legacy (0.3) OMEMO peer, whose element carries a body only, the text
# alone with the bare <jinglepub/> beside the ciphertext. On the device
# the session went to, the row is the session-initiate's (as Conversations
# makes it, whatever the profile) and the announcement only lands on it
# (message.tcl MergeP2pAnnouncement, through RowForSid: from the device
# that offered it alone); elsewhere it is a row with no bytes.
#
# The wire, sending (we are the initiator):
#
#   session-initiate  <content creator=initiator senders=initiator name=MID>
#                       <description xmlns=file-transfer:5><file>name size media-type
#                         <hash algo=sha-256/> (of the wire bytes)</file></description>
#                       [<security xmlns=jet:0 name=MID cipher=aes-128-gcm-nopadding type=axolotl><encrypted/></security>
#                       | <security xmlns=jet:0 name=MID cipher=aes-256|aes-128-gcm-nopadding
#                                   type=https://ns.another.im/jingle/jet-omemo/2><encrypted xmlns=omemo:2/></security>]
#                       <transport xmlns=webrtc-datachannel:1 sctp-port max-message-size>
#                         <transport xmlns=ice-udp:1 ufrag pwd><fingerprint/><candidate/>...</transport>
#                       </transport>
#                     (the <fingerprint xmlns=dtls:0/> sealed, <fingerprint xmlns=NS_OMEMO_DTLS>
#                      <encrypted/></fingerprint>, with a device advertising NS_DTLS_SEAL)
#                     | <transport xmlns=s5b:1 sid dstaddr=SHA1(sid+us+peer) mode=tcp>
#                         <candidate cid host jid port priority type=direct|proxy/>...</transport>
#                     | <transport xmlns=ibb:1 block-size sid/>
#   transport-info    candidates, inside the same wrapper; for s5b
#                     <candidate-used cid/> | <candidate-error/>, then from the
#                     offerer of a nominated proxy <activated cid/> | <proxy-error/>
#   <- session-accept the peer's transport (the answer SDP) with the description echoed
#   dataChannel open  -> the file, DATA_CHUNK at a time, DATA_WINDOW in flight
#   (no session-info <checksum/>: the offer's <hash/> is the one it would
#   carry, and a receiver that verified on it may have ended the session)
#   <- session-info   <received name=MID/>, then <- session-terminate <success/>  -> done
#                     (the host hears `done` at the <received/>; the session
#                     stays until the peer's terminate, acked as XEP-0166 §6.7
#                     has it, or TERMINATE_WAIT_MS later we end it <success/>)
#   no word within DONE_GRACE_MS -> failed `unconfirmed` (no upload: the peer
#   may hold the file); <- session-terminate <media-error/> -> the receiver
#   refused bytes that did not verify, and the file goes by upload
#
#   ICE failed as the initiator: the next transport of the session's
#   order both ends have, by transport-replace (never a second data
#   channel: a replace to the transport the session has crashes some peers)
#   -- s5b with our candidates (the peer's come in its transport-accept),
#   or ibb when the peer speaks IBB and the file is small enough -- and
#   SOCKS5 that comes to nothing goes on to ibb the same way, as does a
#   replace the peer refuses (transport-reject, or an iq error);
#   transport-accept restarts the bytes over the new transport. Anything else that ends the session
#   before the last byte ends it `failed`, and the caller falls back to
#   HTTP unless the peer said `decline` or `cancel`.
#
#   An offer on a data channel accepted once the account's connections go
#   through a proxy (none to be had: ICE would go around it): the
#   responder sends transport-replace with an ibb transport, the initiator
#   answers transport-accept, and the session-accept, over IBB, follows;
#   a transport-reject ends it unsupported-transports.
#
# Asking again (XEP-0234 §5): `file request_direct` on an offer's row that
# ended without its file sends a session-initiate with senders=responder
# and the <file/> the offer named (its hashes, and <range offset/> when the
# start was kept); the device holding the file answers with a
# session-accept and sends (it opens the IBB stream, or answers the data
# channel the requester offered). Resuming (§6): a session-accept, or a
# request, carrying <range offset=N/> makes the sender start at N. See the
# section "Asking again" below for what is kept and what may be asked for.
#
# Receiving mirrors it: the initiate is parsed and the row inserted; a
# contact's offer under the autofetch cap is accepted at once, another
# waits `offered` for `file accept`/`file decline`; the accept stands up
# the pc (or the ibb handler), the bytes land in a .part, and at the last
# byte the session is `verifying`: the file is taken only once every hash
# the sender gave -- the offer's <hash/>, a <checksum/> -- that we can
# compute (file.tcl's hash_check: sha-256, sha-512, sha3-256, sha3-512,
# blake2b-256, blake2b-512) matches; with none yet the checksum is waited for CHECKSUM_WAIT_MS. A
# plain file with no hash we can compute (none in the offer, or only in
# functions we lack, and no checksum by the end of the wait or the
# sender's terminate: Dino may send none) is kept, marked unverified (a
# JET file's GCM tag is its check). A mismatch ends the session
# media-error with nothing filed; a match sends `received` and the
# terminate, and the file module files the bytes under
# `p2p:<sha-256 of the bytes as stored>/<name>` (file.tcl, p2p_land),
# ciphertext with its key row for a JET transfer.
#
# JET (XEP-0391), under one of two envelopes (JetProfile):
#   - JET-OMEMO 2, ours (https://ns.another.im/jingle/jet-omemo/2, written up for the XSF
#     in docs/proposals/jet-omemo-2.md), when the chat writes OMEMO 2 (omemo
#     ChatProfiles) and the device advertises it: a fresh key (32 bytes for
#     AES-256-GCM when the device advertises that cipher, else 16) and a
#     12-byte IV go as <secret sid name cipher>base64(key|iv)</secret> in the
#     XEP-0420 envelope of a full OMEMO 2 message (omemo `encrypt_content` /
#     `decrypt_content`), bound to the session, the content and the cipher
#     (Jet2Security, OpenJet2). OMEMO 2's payload-less message is its empty
#     one and its header has no <iv/>, so XEP-0396 cannot be carried in it.
#     The receiver takes the envelope as the proposal says: <to/> us,
#     <time/> within five minutes of its clock (JET2_TIME_SKEW), no <body/>.
#   - XEP-0396 under OMEMO 0.3 otherwise: a fresh 16-byte key wrapped in an
#     OMEMO key-transport message, the IV its header IV (omemo `keyTransport`
#     / `openKeyTransport`), AES-128-GCM only; in a chat that writes OMEMO
#     2 never to a device advertising JET-OMEMO 2, nor to one on the peer's
#     OMEMO 2 list whatever it advertises (the downgrade rule: JET-OMEMO 2
#     or an upload there).
# Either way the file is sealed and its tag checked in memory, so JET
# carries at most JET_MAX at both ends.
# The wire carries AES-GCM(key, iv, file) with the 16-byte tag appended, so
# the wire size is the size plus sixteen and the <size> stays the file's
# (::tacky::omemo::media_encrypt_with). Both cipher identifiers are
# advertised with JET; JET-OMEMO 2 only when the omemo module speaks OMEMO 2
# with XEP-0420 (HaveJet2). A build without the primitives sends nothing
# direct in an OMEMO chat (the caller falls back to HTTP, which has its own
# aesgcm) and answers a JET offer with security-error, as it does a type and
# an OMEMO element of different profiles, XEP-0396 under AES-256-GCM, a
# secret bound to another session, content or cipher, or a key from a
# device the user declined.
#
# A data channel's DTLS fingerprints are sealed with OMEMO, as a call's are,
# with a device advertising NS_DTLS_SEAL: see "Sealed DTLS fingerprints".

package require tacky::media

tacky::type tacky_jinglefile {
    option -client -readonly yes

    typevariable NS_JINGLE  urn:xmpp:jingle:1
    typevariable NS_FT      urn:xmpp:jingle:apps:file-transfer:5
    typevariable NS_FT_ERR  urn:xmpp:jingle:apps:file-transfer:errors:0
    typevariable NS_DC      urn:xmpp:jingle:transports:webrtc-datachannel:1
    typevariable NS_ICE     urn:xmpp:jingle:transports:ice-udp:1
    typevariable NS_IBB     urn:xmpp:jingle:transports:ibb:1
    typevariable NS_IBB_XEP http://jabber.org/protocol/ibb
    typevariable NS_S5B     urn:xmpp:jingle:transports:s5b:1
    typevariable NS_JET     urn:xmpp:jingle:jet:0
    typevariable NS_JET_OMEMO urn:xmpp:jingle:jet-omemo:0
    # JET-OMEMO 2, libtacky's own profile (docs/proposals/jet-omemo-2.md):
    # the transport secret in an OMEMO 2 envelope.
    typevariable NS_JET_OMEMO2 https://ns.another.im/jingle/jet-omemo/2
    # How far, in seconds, a JET-OMEMO 2 envelope's <time/> may be from the
    # clock here either way (the proposal's section 5.2): a session-initiate
    # is answered as it arrives, so its secret was sealed just before.
    typevariable JET2_TIME_SKEW 300
    # A data-channel session's DTLS fingerprint sealed with OMEMO, as a
    # call's is (calls.tcl, "OMEMO-verified DTLS"): advertised by a device
    # that seals its own and wants the peer's sealed.
    typevariable NS_DTLS_SEAL https://ns.another.im/jingle/dtls-omemo/0
    typevariable NS_OMEMO_DTLS http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
    typevariable NS_HASHES  urn:xmpp:hashes:2
    typevariable NS_THUMBS  urn:xmpp:thumbs:1
    typevariable NS_AXOLOTL eu.siacs.conversations.axolotl
    typevariable JET_CIPHER urn:xmpp:ciphers:aes-128-gcm-nopadding:0
    typevariable JET_CIPHER_256 urn:xmpp:ciphers:aes-256-gcm-nopadding:0
    # AES-128-GCM as XEP-0396's legacy offers spell it: its Example 1 has no
    # ":0" (its text names XEP-0391's registered URN, with one), and the
    # clients that speak it -- Dino (AES_128_GCM_URI in its jet_omemo
    # plugin) and Conversations (Content.setSecurity, getSecurity) --
    # write and accept only this spelling: Dino answers ":0"
    # feature-not-implemented, Conversations does not see the key at all.
    # So a XEP-0396 offer is sent with it; on receipt
    # either spelling is taken (CipherKeyLen). JET-OMEMO 2 keeps ":0".
    typevariable JET_CIPHER_LEGACY urn:xmpp:ciphers:aes-128-gcm-nopadding
    typevariable JET_KEY_LEN 16
    typevariable JET_IV_LEN 12
    # The largest file sent or taken under JET, in bytes: AES-GCM is sealed
    # and its tag checked over the whole file in memory at both ends, so a
    # larger one would be an out-of-memory crash on a phone (and again on
    # every retry). A larger file in an OMEMO chat goes by upload; a larger
    # JET offer is refused not-acceptable before its key is opened.
    typevariable JET_MAX 268435456
    # A seal whose keys are still being fetched waits a step and tries again,
    # as a call's description does (calls.tcl ShipDescription).
    typevariable SEAL_WAIT_STEP_MS 250
    typevariable SEAL_WAIT_STEPS   20
    # How long a send in an OMEMO chat whose keys are still being fetched
    # waits for them (state `keys`) before the file goes by upload; as long
    # as a retraction is held for them (message.tcl RetractionHoldMs).
    typevariable KEYS_WAIT_MS      30000
    typevariable GCM_TAG_LEN 16

    typevariable IBB_MAX    1048576   ;# a bigger file over IBB would take minutes
    typevariable IBB_BLOCK  4096
    typevariable CONNECT_TIMEOUT_MS 60000
    # An active transfer with no byte moving for this long has stalled: a
    # peer gone quiet, a channel that stopped draining. It fails as a
    # transport that died, as a connect that never came does.
    # The receiver waits STALL_SLACK_MS longer: the sender alone can move the
    # file to the next transport, and both waits start with the same byte, so
    # a receiver as quick as it ended the session the replace was on its way
    # to. With a sender that is gone the receiver ends it then.
    typevariable STALL_TIMEOUT_MS   60000
    typevariable STALL_SLACK_MS     30000
    # How long an offer waits for the user's Accept: the installation
    # setting `offer_timeout`, as a call rings (setting.tcl
    # tacky_offer_timeout_ms; 60 s unset). The sender gives up then
    # (OfferWaitMs, ArmOfferWait) and ends the session `timeout`; the
    # receiver holds its offer OFFER_SLACK_MS longer (OfferTtlMs), so the
    # sender's terminate ends it first and an older sender's silence ends
    # it all the same. A receiver whose own setting runs out first ends
    # it `timeout` too (OnOfferExpired), so the sender still uploads. Each, set here (ms), stands in for the setting: the
    # suites' seam.
    typevariable OFFER_TTL_MS       ""
    typevariable OFFER_WAIT_MS      ""
    typevariable OFFER_SLACK_MS     30000
    # Incoming sessions (offers pending an answer and transfers under way)
    # held at once, per peer bare JID and in all: each is a row, a timer
    # and, once accepted, a peer connection and a .part. One past either is
    # refused resource-constraint (XEP-0166 §6.3.2).
    typevariable INCOMING_PER_PEER 8
    typevariable INCOMING_MAX      32
    typevariable DONE_GRACE_MS      30000
    # After the receiver's <received/> the sender is done, but the session
    # is the receiver's to end (XEP-0234 §6.6: its terminate follows the
    # receipt) and ours to acknowledge (XEP-0166 §6.7), so it is kept this
    # long for that terminate; a receiver that sends none gets ours,
    # <success/>, and the session ends either way.
    typevariable TERMINATE_WAIT_MS  5000
    # A received file with no hash yet waits this long after its last byte
    # for the sender's <checksum/> (Verify): then a file with no hash we can
    # compute is kept unverified. The
    # checksum leaves right behind the last byte (SentEverything) and needs
    # one trip through the server, well under a second on a live stream;
    # ten seconds covers a slow link many times over, and stays a third of
    # DONE_GRACE_MS so our receipt still reaches a sender that, like ours,
    # gives up on it after that.
    typevariable CHECKSUM_WAIT_MS   10000
    typevariable ROW_MEMORY_MS      600000
    # The session-initiates this device has read, as (sid, sender's full
    # JID), refused when seen again within this long (OnJingleIq); at most
    # SEEN_INITIATES_MAX, the oldest forgotten first.
    typevariable SEEN_INITIATE_MS   600000
    typevariable SEEN_INITIATES_MAX 256
    typevariable MAX_PENDING_CANDIDATES 64
    # Kept for asking again and resuming (Request, MaybeKeepPartial).
    typevariable SENT_MAX     64
    # Offers received, kept so their file can be asked for again (Request).
    # Only a successful receive removes one, and declined, expired and
    # failed ones stay after their rows, so the oldest rows' go first past
    # this; an offer that old is asked for again by an upload, not a
    # request. 128 is twice the sent side's, since a declined one is kept.
    typevariable OFFER_MAX    128
    typevariable PARTIALS_MAX 8
    typevariable SCTP_PORT 5000
    # XEP-0260 §2.5's type preferences, the high half of a priority.
    typevariable S5B_TYPE_PREF {direct 126 assisted 120 tunnel 110 proxy 10}
    # A peer's candidates past this many are not tried.
    typevariable S5B_MAX_CANDIDATES 8
    # How long the candidates (the addresses, the proxies) may take to
    # gather: what has come by then is offered.
    typevariable S5B_GATHER_MS 12000
    # The transports a transfer may use, best first, as `set_transports`
    # orders them when the account has said nothing.
    typevariable TRANSPORT_ORDER {datachannel socks5 ibb}

    variable client
    variable Sessions   ;# sid -> dict (see NewSession)
    variable RowBySid   ;# sid -> {chat ts peer}: rows this device made for an offer,
                        ;# kept ROW_MEMORY_MS past the end for the announcement's merge
    variable Fd         ;# array: sid -> open channel (the file being sent or received)
    variable SeenInitiates {} ;# {key ms} per session-initiate read, oldest first
    variable Swept 0    ;# attachments/p2p swept of what a crash left (SweepP2pCache)
    variable s5b        ;# the XEP-0065 mechanics (s5b.tcl), "" in a build without sockets

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set Sessions [dict create]
        set RowBySid [dict create]
        array set Fd {}
        $client caps addFeature $NS_FT
        $client caps addFeature $NS_IBB
        $self AdvertiseDataChannel
        # XEP-0260 wherever there are sockets: through a proxy too, where
        # the candidates are the server's proxy, reached through it.
        set s5b [tacky_s5b ${selfns}::s5b -client $client]
        if {[$s5b available]} {
            $client caps addFeature $NS_S5B
        } else {
            $s5b destroy
            set s5b ""
        }
        # Claimed only with a ratchet and the key-transport primitive behind
        # it, as calls.tcl claims its draft.
        if {[$self HaveJet]} {
            $client caps addFeature $NS_JET
            $client caps addFeature $NS_JET_OMEMO
            $client caps addFeature $JET_CIPHER
            $client caps addFeature $JET_CIPHER_256
        }
        # Only when the omemo module speaks OMEMO 2 and has XEP-0420.
        if {[$self HaveJet2]} {
            $client caps addFeature $NS_JET_OMEMO2
        }
        if {[$self HaveSeal]} {
            $client caps addFeature $NS_DTLS_SEAL
        }
        $client bus subscribe $self <Ready> [mymethod OnFreshStream]
        # What a message parked for keys is retried on (message.tcl).
        foreach ev {omemo:<SessionReady> omemo:<DevicelistResolved> omemo:<SelfReady>} {
            $client bus subscribe $self $ev [mymethod OnOmemoKeys]
        }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach sid [dict keys $Sessions] {
            catch {$self Teardown $sid}
        }
        # Teardown arms the row memory's ForgetRow, and the offer and
        # connect clocks of sessions it did not reach would fire too: all
        # into a command gone with this instance (calls.tcl has the proc).
        cancel_instance_timers $selfns
        if {$s5b ne ""} { catch {$s5b destroy} }
    }

    # The direct transfers not over yet, an offer still unanswered among
    # them: what `storage close_main` waits for (tacky_type MainTierBusy).
    method live_count {} {
        # A sent file the receiver confirmed waits only for its terminate.
        set n 0
        dict for {sid s} $Sessions {
            if {[dict get $s state] ne "done"} { incr n }
        }
        return $n
    }

    # =========================================================================
    # What this build can do
    # =========================================================================

    # A data channel is ICE over UDP, which a SOCKS5 proxy cannot carry:
    # an account whose connections go through one (account.tcl's proxy,
    # tor and i2p) has none, and its direct transfers ride IBB, inside the stream
    # and so inside the proxy.
    method HaveDataChannel {} {
        if {![catch {$client cget -proxy} route] && $route ne ""} { return 0 }
        return [expr {![catch {::tacky::media capability dataChannel} v] && $v}]
    }

    # The data-channel transport is advertised while there is one: at
    # construction, and again when the account's route moves (account.tcl
    # RouteChanged), so a peer is not offered a transport a proxy took away
    # nor kept from one the proxy's removal gave back.
    method AdvertiseDataChannel {} {
        if {[$self HaveDataChannel]} {
            $client caps addFeature $NS_DC
        } else {
            $client caps removeFeature $NS_DC
        }
    }

    # JET needs the omemo module's key-transport pair and its keyed
    # cipher (stream O of JINGLE-FT.md); a build without either sends no
    # direct file in an OMEMO chat.
    method HaveJet {} {
        if {![::xmpp::client::omemo::extension_present]} { return 0 }
        if {[llength [info commands ::tacky::omemo::media_encrypt_with]] == 0} { return 0 }
        return 1
    }

    # Whether a file to $full can go under JET: this build has it, and the
    # device advertises JET and a key-transport profile we both speak
    # (JetProfile; XEP-0391 §3: a peer without it would take the
    # ciphertext for the file). The policy's question (message.tcl
    # DirectTarget, through `target`); `send` asks JetProfile itself.
    method CanJet {full} {
        if {![$self HaveJet]} { return 0 }
        return [expr {[llength [$self JetProfile $full]] > 0}]
    }

    # JET-OMEMO 2 needs JET, OMEMO 2 among the profiles the omemo module
    # speaks, and XEP-0420's envelope (tacky::xmpp::sce) to carry the secret.
    method HaveJet2 {} {
        if {![$self HaveJet]} { return 0 }
        if {"v2" ni $::xmpp::client::omemo::PROFILES} { return 0 }
        if {[llength [info commands ::tacky::xmpp::sce::wrap]] == 0} { return 0 }
        return 1
    }

    # Sealing a DTLS fingerprint needs a ratchet (calls.tcl's rule for its
    # draft) and the omemo module in this client (not the call tier's).
    method HaveSeal {} {
        if {[catch {$client has omemo} has] || !$has} { return 0 }
        return [::xmpp::client::omemo::extension_present]
    }

    # Whether a data-channel session with $full seals its DTLS fingerprints
    # both ways: the device advertises the seal and we can make one. Not the
    # chat's OMEMO switch: a fingerprint sealed in a plaintext chat costs
    # nothing and keeps the server out of the DTLS handshake.
    method SealWanted {full} {
        if {![$self HaveSeal]} { return 0 }
        return [expr {$NS_DTLS_SEAL in [$self PeerFeatures $full]}]
    }

    # The JET profile and cipher a send to $full under OMEMO uses, or "": the
    # OMEMO 2 profile (ours) when the device advertises it and the chat
    # writes OMEMO 2 (omemo ChatProfiles), with AES-256-GCM when the device
    # advertises that cipher; else XEP-0396 under OMEMO 0.3, with
    # AES-128-GCM, when the device advertises XEP-0396 -- but never to a
    # device that advertises JET-OMEMO 2 in a chat that writes OMEMO 2 (or
    # whose profiles cannot be told): JET-OMEMO 2 or nothing there (the
    # proposal's downgrade rule), so a file that cannot go under it is
    # uploaded instead. XEP-0396 stays for a chat set to OMEMO 0.3, and for
    # a device that advertises it alone while the peer has a usable device
    # off its OMEMO 2 list: a device on that list gets JET-OMEMO 2 or
    # nothing (the proposal's section 8), as the advertisement is the
    # server's to strip; omemo keyTransport leaves such devices out of the
    # key, so one that is the target cannot open it and the file is
    # uploaded.
    method JetProfile {full} {
        set feats [$self PeerFeatures $full]
        if {$NS_JET ni $feats} { return "" }
        set told [expr {![catch {$client omemo ChatProfiles [jid bare $full]} cp]}]
        if {$NS_JET_OMEMO2 in $feats && (!$told || "v2" in [dict get $cp profiles])} {
            if {![$self HaveJet2]} { return "" }
            set cipher [expr {$JET_CIPHER_256 in $feats ? $JET_CIPHER_256 : $JET_CIPHER}]
            return [list v2 $cipher]
        }
        if {$NS_JET_OMEMO in $feats && $told && ("v2" ni [dict get $cp profiles]
                || [jid bare $full] in [dict get $cp legacy_jids])} {
            return [list legacy $JET_CIPHER_LEGACY]
        }
        return ""
    }

    # The key length of a JET cipher, "" for one we do not know; AES-GCM
    # with and without the ":0" (JET_CIPHER_LEGACY).
    proc CipherKeyLen {cipher} {
        switch -- $cipher {
            urn:xmpp:ciphers:aes-128-gcm-nopadding:0 -
            urn:xmpp:ciphers:aes-128-gcm-nopadding { return 16 }
            urn:xmpp:ciphers:aes-256-gcm-nopadding:0 -
            urn:xmpp:ciphers:aes-256-gcm-nopadding { return 32 }
        }
        return ""
    }

    # The features one resource of a bare JID advertises, {} when unknown.
    method PeerFeatures {full} {
        set bare [jid bare $full]
        set res [jid resource $full]
        set entries [$client presence resources -jid $bare]
        if {![dict exists $entries $res]} { return {} }
        set info [dict get $entries $res client]
        if {$info eq "" || ![dict exists $info features]} { return {} }
        return [dict get $info features]
    }

    # Which transports a transfer of $size bytes to $full may use, best
    # first in the account's order (`set_transports`, by default
    # TRANSPORT_ORDER): `datachannel` when both ends have it, `socks5`
    # (XEP-0260) when both ends have it, `ibb` when the peer speaks it and
    # the file is small enough. {} means no direct transfer.
    method Transports {full size} {
        set feats [$self PeerFeatures $full]
        if {$NS_FT ni $feats} { return {} }
        set out {}
        foreach t [$self TransportOrder] {
            switch -- $t {
                datachannel {
                    if {[$self HaveDataChannel] && $NS_DC in $feats} { lappend out datachannel }
                }
                socks5 {
                    if {[$self HaveS5b] && $NS_S5B in $feats} { lappend out socks5 }
                }
                ibb {
                    if {$NS_IBB in $feats && $size <= $IBB_MAX} { lappend out ibb }
                }
            }
        }
        return $out
    }

    method HaveS5b {} { return [expr {$s5b ne ""}] }

    # The full JID a direct transfer of $size bytes to $bare would go to, or
    # "": the highest-priority resource whose caps hold XEP-0234 and a
    # transport we can use -- and, with $encrypt (an OMEMO chat), JET with
    # a profile we both speak (CanJet) for a file no larger than JET_MAX,
    # since an encrypted chat never sends a file in the clear. Among those of
    # one priority, the device someone is
    # likeliest to be at, whose Accept is seen (TargetRank): available or
    # free for chat before away, dnd and xa; not idle before idle (XEP-0319),
    # and the more lately idle first; then the one that came online last
    # (presence order: a session left running somewhere came first).
    method target {bare size {encrypt 0}} {
        set best ""
        set bestRank ""
        dict for {res entry} [$client presence resources -jid $bare] {
            set full $bare/$res
            if {[llength [$self Transports $full $size]] == 0} continue
            if {$encrypt && ($size > $JET_MAX || ![$self CanJet $full])} continue
            set rank [TargetRank $entry]
            if {$best eq "" || [TargetBetter $rank $bestRank]} {
                set best $full
                set bestRank $rank
            }
        }
        return $best
    }

    # Why `target` names no device for the same arguments, as {WORD ?LIMIT?}:
    #   offline      no device of theirs is online
    #   unknown      one is whose features are not known yet (its caps are
    #                still asked): it may be able to
    #   unsupported  none online takes a file directly (in an OMEMO chat,
    #                encrypted)
    #   too-large    one would take a file of at most LIMIT bytes: IBB_MAX
    #                where only IBB is left, JET_MAX in an OMEMO chat, which
    #                holds for every device and so is said of one offline or
    #                unknown too (waiting for it would not help)
    method refusal {bare size {encrypt 0}} {
        set entries [$client presence resources -jid $bare]
        set unknown 0
        set limit 0
        dict for {res entry} $entries {
            set full $bare/$res
            if {[dict get $entry client] eq ""} {
                if {[$client presence capsVer $full] ne ""} { set unknown 1 }
                continue
            }
            if {![llength [$self Transports $full 0]] || ($encrypt && ![$self CanJet $full])} continue
            set max [expr {[llength [$self Transports $full [expr {$IBB_MAX + 1}]]] ? $JET_MAX : $IBB_MAX}]
            if {$encrypt} { set max [expr {min($max, $JET_MAX)}] }
            set limit [expr {max($limit, $max)}]
        }
        if {$limit && !$unknown} { return [list too-large $limit] }
        if {$encrypt && $size > $JET_MAX && [$self HaveJet]
                && ($limit || $unknown || ![dict size $entries])} {
            return [list too-large $JET_MAX]
        }
        if {$unknown} { return unknown }
        return [expr {[dict size $entries] ? "unsupported" : "offline"}]
    }

    # {priority show idle} of a resource's presence entry, each larger for a
    # device likelier to see an offer: the priority as given (0 if none),
    # the show (available and chat 3, away 2, dnd 1, xa 0), and not idle
    # as the latest idle_since there can be.
    proc TargetRank {entry} {
        set pri [dict getdef $entry priority 0]
        if {![::tacky::xmpp::isint $pri]} { set pri 0 }
        switch -- [dict getdef $entry show available] {
            away    { set show 2 }
            dnd     { set show 1 }
            xa      { set show 0 }
            default { set show 3 }
        }
        set idle [dict getdef $entry idle_since 0]
        if {![::tacky::xmpp::isint $idle] || $idle <= 0} { set idle 0x7fffffffffffffff }
        return [list $pri $show $idle]
    }

    # Whether rank $a is at least as good as $b, a tie going to $a: the
    # later resource in presence order, which came online last.
    proc TargetBetter {a b} {
        foreach x $a y $b {
            if {$x > $y} { return 1 }
            if {$x < $y} { return 0 }
        }
        return 1
    }

    # =========================================================================
    # Sending
    # =========================================================================

    # send -id TS -chat CHAT -oid OID -to FULL -path P -att DICT -encrypt 0|1
    #      -command CB
    # Starts a direct transfer of the file at -path to -to. Returns 1 when a
    # session was started (the -command will be called exactly once with
    # `ok URL`, `failed REASON FALLBACK` or `cancelled`), 0 when nothing
    # direct is possible right now and the caller should upload instead.
    # An OMEMO chat whose keys are still being fetched (the first file after
    # a sign-in) starts a session in state `keys`: the transfer is there
    # for the host to show and cancel, the peer hears nothing yet, and the
    # offer goes once OMEMO has the keys (OnOmemoKeys), else the file goes
    # by upload after KEYS_WAIT_MS.
    method send {args} {
        array set opts {-id "" -chat "" -oid "" -to "" -path "" -att {} \
            -encrypt 0 -command ""}
        array set opts $args
        set path $opts(-path)
        set full $opts(-to)
        if {$full eq "" || ![jid valid $full] || [jid resource $full] eq ""} { return 0 }
        if {![file isfile $path] || ![file readable $path]} { return 0 }
        set size [file size $path]
        if {[llength [$self Transports $full $size]] == 0} { return 0 }
        set jet [expr {$opts(-encrypt) ? 1 : 0}]
        set keys {}
        if {$jet} {
            lassign [$self JetKeys $full $size] got keys
            if {$got eq "no"} {
                jlog inform "direct transfer to $full: $keys; uploading instead"
                return 0
            }
        }
        set sid [$self NewSid]
        set att $opts(-att)
        set name [dict getdef $att name [file tail $path]]
        if {$name eq ""} { set name [file tail $path] }
        set mime [dict getdef $att mime [attachment_mime $name]]
        set s [$self NewSession $sid $full 1 send]
        dict set s transfer_id $opts(-id)
        dict set s chat $opts(-chat)
        dict set s oid $opts(-oid)
        dict set s row_ts $opts(-id)
        dict set s name $name
        dict set s size $size
        dict set s mime $mime
        dict set s path $path
        dict set s jet $jet
        dict set s cmd $opts(-command)
        # XEP-0264 in the offer's <file/>: the host's thumbnail, served by
        # cid (XEP-0231: an IQ has room for one payload, so the bytes are
        # fetched, never inlined). Not under JET: the description and the
        # fetch cross the server in clear, and the picture would with them.
        if {!$jet} {
            lassign [thumb_data_parts [dict getdef $att thumb ""]] tMime tData
            if {$tData ne "" && [thumb_data_uri $tMime $tData] ne ""} {
                set cid [$client bob put [string tolower $tMime] [binary decode base64 -strict $tData]]
                dict set s thumb [dict create cid $cid mime $tMime \
                    width [dict getdef $att thumb_width 0] height [dict getdef $att thumb_height 0]]
            }
        }
        dict set Sessions $sid $s
        if {$jet && $got eq "wait"} {
            jlog inform "direct transfer $sid to $full: waiting for keys ($keys)"
            dict set Sessions $sid state keys
            $self OpenTransfer $sid [lindex [$self Transports $full $size] 0]
            # The host's reaction to the transfer may have cancelled it.
            if {[dict exists $Sessions $sid]} {
                dict set Sessions $sid timer \
                    [tacky::clock after $KEYS_WAIT_MS [mymethod TryKeys $sid 1]]
            }
            return 1
        }
        if {[catch {$self PrepareWire $sid $keys} err]} {
            dict unset Sessions $sid
            jlog inform "direct transfer to $full: $err; uploading instead"
            return 0
        }
        $self OpenTransfer $sid [dict get $Sessions $sid transport]
        $self Offer $sid
        return 1
    }

    # The key material a file of $size bytes to $full goes under: {ok
    # KEYS}, KEYS {jet_profile cipher key iv security} of the session;
    # {wait WHY} while OMEMO still fetches what it needs; {no WHY}.
    method JetKeys {full size} {
        # XEP-0391 §3: JET only to a peer that says it speaks it, with
        # the OMEMO envelope we wrap the key in. A peer without it would
        # take the ciphertext for the file.
        if {$NS_JET ni [$self PeerFeatures $full]} { return {no "the device takes no JET"} }
        if {$size > $JET_MAX} { return [list no "$size bytes is past JET's $JET_MAX"] }
        set bare [jid bare $full]
        # The profile is chosen once the peer's lists are in, every one its
        # chat may use, answered or refused: with the OMEMO 2 list still on
        # its way a device on both read as one of OMEMO 0.3 alone, and its
        # file's key went under that.
        if {[catch {$client omemo RequireLists $bare} err opts]
                && [lindex [dict getdef $opts -errorcode {}] 0] eq "TACKY_OMEMO_NOT_READY"} {
            return [list wait "no JET key ($err)"]
        }
        lassign [$self JetProfile $full] profile cipher
        if {$profile eq ""} { return {no "the device takes no JET we speak"} }
        set security ""
        if {[catch {
            if {$profile eq "v2"} {
                # The secret is drawn here and sealed into the initiate
                # (ShipInitiate, Jet2Security), which names the content it
                # is bound to; whether OMEMO 2 reaches the peer is asked now.
                $client omemo PlanWith $bare v2
                set key [tacky::omemo::random [CipherKeyLen $cipher]]
                set iv [tacky::omemo::random $JET_IV_LEN]
            } else {
                set kt [$client omemo keyTransport $bare $JET_KEY_LEN]
                set key [dict get $kt key]
                set iv [dict get $kt iv]
                set security [dict get $kt enc]
            }
        } err opts]} {
            set wait [expr {[lindex [dict getdef $opts -errorcode {}] 0] eq "TACKY_OMEMO_NOT_READY"}]
            return [list [expr {$wait ? "wait" : "no"}] "no JET key ($err)"]
        }
        return [list ok [dict create jet_profile $profile cipher $cipher \
            key $key iv $iv security $security]]
    }

    # OMEMO has something new, of a peer or (<SelfReady>, no -jid) of our
    # own account: the sends waiting for keys look again.
    method OnOmemoKeys {args} {
        set jid [dict getdef $args -jid ""]
        foreach sid [dict keys $Sessions] {
            if {![dict exists $Sessions $sid] || [dict get $Sessions $sid state] ne "keys"} continue
            if {$jid ne "" && ![jid matches-bare $jid [dict get $Sessions $sid peer]]} continue
            $self TryKeys $sid
        }
    }

    # A send in state `keys` offered now that its keys are there, sent by
    # upload when none will come or ($last) none came in time, else still
    # waiting. What the device takes is read again: it, or the OMEMO
    # profile its lists decide, may have changed meanwhile.
    method TryKeys {sid {last 0}} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s state] ne "keys"} return
        lassign [$self JetKeys [dict get $s peer] [dict get $s size]] got keys
        # Settled meanwhile, by an event OMEMO raised as it was asked.
        if {![dict exists $Sessions $sid] || [dict get $Sessions $sid state] ne "keys"} return
        if {$got eq "wait" && !$last} return
        if {$got ne "ok"} {
            $self Fail $sid $keys "" 1
            return
        }
        $self CancelConnectTimer $sid
        if {[catch {$self PrepareWire $sid $keys} err]} {
            $self Fail $sid $err "" 1
            return
        }
        dict set Sessions $sid state new
        $client file p2pTransport [dict get $s transfer_id] \
            [$self TransportName [dict get $Sessions $sid transport]]
        if {[dict exists $Sessions $sid]} { $self Offer $sid }
    }

    # What a send's offer names: the transports, the JET key ($keys, {} for
    # a plain file) and the bytes that cross -- the file, or its ciphertext
    # under that key -- with their hash. Raises when there is none.
    method PrepareWire {sid keys} {
        set s [dict merge [dict get $Sessions $sid] $keys]
        set full [dict get $s peer]
        set path [dict get $s path]
        set transports [$self Transports $full [dict get $s size]]
        if {![llength $transports]} { error "the device takes no direct transfer any more" }
        dict set s seal [$self SealWanted $full]
        dict set s transports $transports
        dict set s transport [lindex $transports 0]
        dict set Sessions $sid $s
        if {[dict get $s jet]} {
            if {[catch {$self EncryptToCache $sid $path [dict get $s key] [dict get $s iv]} wire]} {
                error "encrypt failed ($wire)"
            }
            dict set Sessions $sid wirepath $wire
        } else {
            dict set Sessions $sid wirepath $path
        }
        dict set Sessions $sid wiresize [file size [dict get $Sessions $sid wirepath]]
        # The hash the offer and the checksum carry: of the bytes that cross,
        # which under JET is the ciphertext (a hash of the plaintext in a
        # description the server reads would let it confirm a file it
        # knows).
        dict set Sessions $sid wire_hash [$self WireHash $sid [dict get $Sessions $sid wirepath]]
        # A plain file sent is one its receiver may ask for again (Request).
        if {![dict get $s jet]} { $self KeepSent $sid }
    }

    # The file module's transfer of a send, the host's view of it.
    method OpenTransfer {sid transport} {
        set s [dict get $Sessions $sid]
        $client file p2p_open -id [dict get $s transfer_id] -direction upload \
            -transport [$self TransportName $transport] \
            -peer [dict get $s peer] -total [dict get $s size] -path [dict get $s path] \
            -sid $sid -message [dict get $s transfer_id] -chat [dict get $s chat]
    }

    # The offer on the session's first transport.
    method Offer {sid} {
        # The offer waits for the user's tap at the other end for the
        # offer timeout (OfferWaitMs); the transport's own minute starts at
        # the accept (HandleSessionAccept).
        $self ArmOfferWait $sid
        switch -- [dict get $Sessions $sid transport] {
            datachannel {
                dict set Sessions $sid state offering
                $client extdisco fetch -command [mymethod StartOffer $sid]
            }
            socks5 {
                dict set Sessions $sid content_name file
                dict set Sessions $sid state offering
                $self S5bOffer $sid initiate
            }
            default {
                dict set Sessions $sid ibb_sid [$self NewSid]
                dict set Sessions $sid content_name file
                dict set Sessions $sid state offering
                $self ShipInitiate $sid [$self IbbTransportNode $sid]
            }
        }
    }

    # The initiator's pc: the channel is opened before the offer, and the
    # offer arrives as a localDescription event (OnMediaEvent).
    method StartOffer {sid iceServers} {
        if {![dict exists $Sessions $sid]} return
        if {[set iceServers [$self RelayServers $sid $iceServers]] eq "-"} {
            $self NoRelayToOffer $sid
            return
        }
        if {[catch {$self CreatePc $sid $iceServers} err]} {
            $self Fail $sid "media: $err" failed-transport 1
            return
        }
        set pc [dict get $Sessions $sid pc]
        ::tacky::media openDataChannel $pc -label file
        if {![dict exists $Sessions $sid]} return
        ::tacky::media setLocalDescription $pc -type offer
    }

    # ice_relay_only (extdisco.tcl): a data channel goes over TURN alone,
    # its pc relay-only. None listed: "-", for the caller to go another way;
    # else the servers the pc takes.
    method RelayServers {sid iceServers} {
        dict set Sessions $sid relay_only 0
        if {![$client extdisco relayOnly]} { return $iceServers }
        set turn [extdisco_turn_only $iceServers]
        if {[llength $turn] == 0} { return - }
        dict set Sessions $sid relay_only 1
        return $turn
    }

    # A relay-only data channel with no TURN service to go over, as the
    # initiator. Nothing sent yet (the first offer): the session starts on
    # the next transport of its order, SOCKS5 or IBB; none left, the file
    # goes by upload. A replace on the way: the next transport by
    # transport-replace, as when a data channel fails (OnTransportFailed).
    method NoRelayToOffer {sid} {
        set s [dict get $Sessions $sid]
        set why "ice_relay_only and no TURN service for a data channel"
        if {[dict get $s state] ne "offering"} {
            $self OnTransportFailed $sid $why
            return
        }
        set next [$self NextTransport $sid]
        if {$next eq ""} {
            $self Fail $sid $why "" [expr {[dict get $s direction] eq "send"}]
            return
        }
        jlog inform "direct transfer $sid: $why; offering $next"
        dict set Sessions $sid transport $next
        dict set Sessions $sid content_name file
        $client file p2pTransport [dict get $s transfer_id] $next
        if {$next eq "socks5"} {
            $self S5bOffer $sid initiate
            return
        }
        dict set Sessions $sid ibb_sid [$self NewSid]
        if {[dict get $s direction] eq "recv"} {
            $self IbbStartReceiving $sid
            if {![dict exists $Sessions $sid]} return
        }
        $self ShipInitiate $sid [$self IbbTransportNode $sid]
    }

    # The session-initiate: description, JET security, the transport node.
    method ShipInitiate {sid transportNode} {
        set s [dict get $Sessions $sid]
        set me [$client cget -jid]
        set cname [dict get $s content_name]
        # JET-OMEMO 2: the secret sealed now, bound to this session and
        # content; a seal that cannot be made sends the file by upload.
        if {[dict get $s jet] && [dict get $s jet_profile] eq "v2"} {
            if {[catch {$self Jet2Security $sid $cname} security]} {
                $self Fail $sid "no OMEMO 2 key transport: $security" "" 1
                return
            }
            dict set s security $security
            dict set Sessions $sid security $security
        }
        set jingle [j jingle -ns $NS_JINGLE -action session-initiate -sid $sid \
                -initiator $me {
            j content -creator initiator -senders [dict get $s senders] -name $cname {
                j #as-is [$self DescriptionNode $s]
                if {[dict get $s jet]} {
                    # XEP-0396's type is the OMEMO 0.3 element's namespace,
                    # as Conversations sends it; ours names the profile.
                    set type [if {[dict get $s jet_profile] eq "v2"} {string cat $NS_JET_OMEMO2} else {dict get [dict get $s security] ns}]
                    j security -ns $NS_JET -name $cname -cipher [dict get $s cipher] \
                            -type $type {
                        j #as-is [dict get $s security]
                    }
                }
                j #as-is $transportNode
            }
        }]
        jlog debug "direct transfer $sid: session-initiate to [dict get $s peer] ([dict get $s transport])"
        $client iq request -type set -to [dict get $s peer] -payload $jingle \
            -command [mymethod OnInitiateAck $sid]
    }

    # JET-OMEMO 2's key transport (docs/proposals/jet-omemo-2.md): the
    # session's key and IV, as <secret/> bound to the session, the content
    # and the cipher, in an OMEMO 2 envelope for the peer's devices.
    method Jet2Security {sid cname} {
        set s [dict get $Sessions $sid]
        set secret [j secret -ns $NS_JET_OMEMO2 -sid $sid -name $cname \
            -cipher [dict get $s cipher] \
            -body [binary encode base64 "[dict get $s key][dict get $s iv]"]]
        return [$client omemo encrypt_content [jid bare [dict get $s peer]] [list $secret]]
    }

    # A JET-OMEMO 2 <security/>'s secret opened (HandleSessionInitiate):
    # {ok key K iv V device D trust T fingerprint F} or {failed WHY}. The
    # envelope as the proposal's section 5.2 has it: <from/> the sender
    # (decrypt_content), <to/> present and us (a 1:1 message may leave it
    # out; a secret may not), its <time/> present and within JET2_TIME_SKEW
    # of the clock here, no <body/> in its <content/> (section 6, rule 6),
    # and exactly one <secret/> bound to this session, content and cipher.
    method OpenJet2 {sid cname cipher encNode from} {
        set kt [$client omemo decrypt_content $encNode [jid bare $from]]
        if {[dict get $kt status] ne "ok"} {
            return [list failed "[dict get $kt status] [dict getdef $kt reason {}]"]
        }
        set env [dict get $kt envelope]
        if {[dict get $env to] eq ""} {
            return [list failed "the envelope names no recipient"]
        }
        if {[dict get $env has_body]} {
            return [list failed "the envelope carries a body"]
        }
        set t [dict get $env time]
        if {$t eq "" || abs($t - [tacky::clock seconds]) > $JET2_TIME_SKEW} {
            return [list failed "the envelope's time is not within [expr {$JET2_TIME_SKEW / 60}] minutes of now"]
        }
        set secrets [lmap c [dict get $kt content] {
            if {[dict get $c tag] ne "secret" || [dict get $c ns] ne $NS_JET_OMEMO2} continue
            set c
        }]
        if {[llength $secrets] != 1} {
            return [list failed "the envelope holds [llength $secrets] secrets"]
        }
        set secret [lindex $secrets 0]
        # Bound to this session, this content and this cipher: a secret cut
        # from another initiate, or a cipher attribute the server changed,
        # is refused.
        foreach {attr want} [list sid $sid name $cname cipher $cipher] {
            if {[xsearch $secret -get @$attr] ne $want} {
                return [list failed "the secret names another $attr"]
            }
        }
        set keyLen [CipherKeyLen $cipher]
        if {[catch {binary decode base64 -strict [string trim [dict get $secret body]]} bytes]
                || [string length $bytes] != $keyLen + $JET_IV_LEN} {
            return [list failed "the secret is no [expr {8 * $keyLen}]-bit key and IV"]
        }
        return [list ok key [string range $bytes 0 $keyLen-1] iv [string range $bytes $keyLen end] \
            device [dict get $kt device] trust [dict get $kt trust] \
            fingerprint [dict getdef $kt fingerprint ""]]
    }

    method OnInitiateAck {sid stanza} {
        if {![dict exists $Sessions $sid]} return
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [dict get [stanza_error $stanza] condition]
        # A peer that answers with an error never had the session: the
        # transport is not the fault, but nothing direct is possible.
        $self Fail $sid "session-initiate rejected ($condition)" "" 1
    }

    # The session-accept from the peer: its transport is the answer for
    # our pc, or the go-ahead for IBB. One accept answers our initiate
    # (XEP-0166 §7.2.11): the responder has none to take, and a session
    # past `offering` has had its answer, so a second one is out of order
    # -- taken, it would re-run the range, open the wire file again over
    # the channel in flight and, over IBB, open a stream already open.
    method HandleSessionAccept {stanza jingle sid from} {
        set s [dict get $Sessions $sid]
        if {![dict get $s initiator] || [dict get $s state] ni {offering replacing}} {
            $self IqError $stanza out-of-order
            return
        }
        $self AckIq $stanza
        # The answer came: the transport has its minute from now (an offer
        # waited for the tap under ArmOfferWait).
        if {[dict get $s state] eq "offering"} { $self ArmConnectTimer $sid }
        # XEP-0234 §6: the receiver's <range/>, where it already has the
        # file's start (a resumed transfer).
        if {[dict get $s direction] eq "send"} {
            $self TakeRange $sid [xsearch $jingle content description file -get node]
        }
        # An accept crossing our transport-replace (the initiate's pc
        # failed before its answer arrived): the session is accepted, its
        # range taken, but the transport answered is the one given up;
        # the transport-accept the peer owes carries the one that counts.
        if {[dict get $s state] eq "replacing"} {
            jlog debug "direct transfer $sid: session-accept crossed our transport-replace; awaiting the transport-accept"
            return
        }
        switch -- [dict get $s transport] {
            datachannel {
                set pc [dict get $s pc]
                if {$pc eq ""} {
                    $self Fail $sid "session-accept before our offer" failed-transport 1
                    return
                }
                set opened [$self OpenSealed $sid $jingle $from [dict get $s seal]]
                if {[lindex $opened 0] ne "ok"} {
                    $self Fail $sid [lindex $opened 1] security-error 1
                    return
                }
                set jingle [lindex $opened 1]
                if {[catch {::jinglesdp::to_sdp $jingle -initiator 0} sdp]} {
                    $self Fail $sid "malformed session-accept: $sdp" failed-application 1
                    return
                }
                dict set Sessions $sid state connecting
                ::tacky::media setRemoteDescription $pc -sdp $sdp -type answer
                $self DrainCandidates $sid
            }
            ibb {
                $self TakeIbbBlockSize $sid $jingle
                dict set Sessions $sid state connecting
                # The sender opens the stream: we for an offer; for our
                # request the responder, whose <open/> the handler awaits.
                if {[dict get $s direction] eq "send"} { $self IbbStartSending $sid }
            }
            socks5 {
                dict set Sessions $sid state connecting
                $self S5bTakeCandidates $sid $jingle
                $self S5bDialAll $sid
            }
        }
    }

    # A <range offset/> in a <file/>: the sender starts there. Not under
    # JET (the ciphertext is under this session's key, the start the
    # receiver kept under another's), and only strictly inside the file; a
    # <range/>'s length, a part of the file only, is not honoured: the rest
    # of the file follows the offset, and the receiver checks the whole.
    method TakeRange {sid fileNode} {
        if {$fileNode eq ""} return
        set off [xsearch $fileNode range -get @offset]
        if {$off eq "" || [dict get $Sessions $sid jet]} return
        if {[::tacky::xmpp::isint $off] && $off > 0 && $off < [dict get $Sessions $sid wiresize]} {
            dict set Sessions $sid range_offset $off
        }
    }

    # XEP-0261 §2: the responder may answer a smaller block-size than the
    # one offered, and the initiator then opens with that one. A larger one,
    # or none, leaves ours.
    method TakeIbbBlockSize {sid jingle} {
        set ibb [xsearch $jingle content transport -ns $NS_IBB -get node]
        if {$ibb eq ""} return
        set bs [xsearch $ibb -get @block-size]
        if {[::tacky::xmpp::isint $bs] && $bs >= 1 && $bs < [dict get $Sessions $sid ibb_block]} {
            dict set Sessions $sid ibb_block $bs
        }
    }

    # =========================================================================
    # Receiving
    # =========================================================================

    # A session-initiate carrying a file-transfer description (calls.tcl
    # sends every such one here, and every action for a sid we hold).
    method HandleSessionInitiate {stanza jingle sid from} {
        if {[dict exists $Sessions $sid]} {
            $self IqError $stanza conflict
            return
        }
        if {![jid valid $from] || [jid resource $from] eq ""} {
            $self IqError $stanza bad-request
            return
        }
        set content [lindex [xsearch $jingle content -gather node] 0]
        # (another content of the offer may be the file's: that is no offer of ours)
        set desc [if {$content ne ""} {xsearch $content description -ns $NS_FT -get node}]
        set fileNode [if {$desc ne ""} {xsearch $desc file -get node}]
        if {$content eq "" || $desc eq "" || $fileNode eq ""} {
            $self IqError $stanza bad-request
            return
        }
        set cname [xsearch $content -get @name]
        set name [attachment_display_name [xsearch $fileNode name -get body]]
        set size [xsearch $fileNode size -get body]
        set mime [xsearch $fileNode media-type -get body]
        if {$name eq "" || ![::tacky::xmpp::isint $size] || $size < 0 || $cname eq ""} {
            $self IqError $stanza bad-request
            return
        }
        # Under JET the <file/> crosses the server in clear and nothing
        # authenticates it, while the row it makes is shown as encrypted:
        # the offered type is not taken (the server could name an active
        # one, such as text/html, for the sender's PDF), the name's own
        # mapping stands in (never an active type), and the row says its
        # name is unauthenticated (name_unauthenticated).
        set security [xsearch $content security -ns $NS_JET -get node]
        if {$mime eq "" || $security ne ""} { set mime [attachment_mime $name] }
        # An empty file never completes: the receiver completes on its last
        # byte and the sender's AllSent wants a size, and no byte would
        # cross; nothing of ours offers one (message.tcl's send_file refuses
        # it), so a peer's is refused at once rather than left to the
        # timers at both ends.
        if {$size == 0} {
            jlog inform "direct transfer $sid from $from: an empty file is refused"
            $self IqError $stanza not-acceptable
            return
        }
        # Each incoming session holds a row, a timer and, accepted, a peer
        # connection and a .part: past INCOMING_PER_PEER from one account or
        # INCOMING_MAX in all, one more is refused as XEP-0166 §6.3.2 has a
        # responder without the resources refuse it.
        if {![$self IncomingRoom $from]} {
            jlog inform "direct transfer $sid from $from refused: too many incoming sessions"
            $self IqError $stanza resource-constraint
            return
        }
        # Taken past the cap: remembered now, so one refused with
        # resource-constraint (type wait) and sent again with its sid is no
        # replay.
        $self SeenInitiate $sid $from
        # XEP-0234 §5: senders=responder asks us for a file we hold.
        if {[xsearch $content -get @senders] eq "responder"} {
            $self HandleRequest $stanza $jingle $sid $from $content $fileNode
            return
        }
        set bare [jid bare $from]
        # The stranger rule (message.tcl StrangerBlocked, MEDIA.md §5.4)
        # holds for a file as for a message or a call (calls.tcl
        # HandleJmiPropose): an offer from anyone would make a row, ask its
        # thumbnail of the offerer and wait for an answer, as often as
        # anyone cares to send one. It is refused as an IQ nobody handles
        # is, which says no more than that. Our own devices are never
        # strangers.
        # A room's occupant (room/nick of a room we are in, joining,
        # bookmarked or subscribed to) is refused as calls.tcl refuses its
        # call (FromRoomOccupant there, asked here: every initiate comes
        # through calls.tcl): a direct transfer is between accounts, and
        # the room's bare JID, which the stranger rule admits for the
        # room's sake, would let anyone in a public room file an offer
        # under the room's chat as if posted there and, with autofetch
        # `always`, have a data channel give our addresses to them.
        if {![catch {$client calls FromRoomOccupant $from $stanza} occupant] && $occupant} {
            jlog debug "direct transfer $sid from $from refused: an occupant of a room, not an account"
            $self IqError $stanza service-unavailable
            return
        }
        if {![jid matches-bare $from [$client cget -jid]]
                && [tacky_stranger $client $bare $stanza 1]} {
            jlog debug "direct transfer $sid from $bare refused: no subscription and messages_from_strangers is off"
            $self IqError $stanza service-unavailable
            $client emit message <Blocked> -from $bare -reason stranger
            return
        }
        set s [$self NewSession $sid $from 0 recv]
        dict set s content_name $cname
        dict set s name $name
        dict set s size $size
        dict set s mime $mime
        # The row goes under the sender's bare JID.
        dict set s chat [jid norm $bare]
        dict set s desc $desc
        # XEP-0234 §5: the <hash/> the offer names, of the bytes that will
        # cross (the ciphertext under JET), checked before the file is taken.
        dict set s offered_hashes [hash_nodes $fileNode]
        # JET: openable, or the session ends before anything else happens.
        if {$security ne "" && $size > $JET_MAX} {
            # Sealed and checked whole in memory: refused before the key is
            # opened, which would spend the ratchet's message key.
            jlog inform "direct transfer $sid from $from: a JET file of $size bytes is past $JET_MAX"
            $self IqError $stanza not-acceptable
            return
        }
        if {$security ne ""} {
            set encNode [$client omemo FindEncrypted $security]
            set cipher [xsearch $security -get @cipher]
            # JET-OMEMO 2 by its type and an OMEMO 2 element; XEP-0396 by an
            # OMEMO 0.3 one, under AES-128-GCM only.
            set v2 [expr {[xsearch $security -get @type] eq $NS_JET_OMEMO2}]
            set why ""
            if {$encNode eq "" || ![$self HaveJet]} {
                set why "no JET here"
            } elseif {$v2 && (![$self HaveJet2] || [dict get $encNode ns] ne "urn:xmpp:omemo:2"
                    || [CipherKeyLen $cipher] eq "")} {
                set why "no JET-OMEMO 2 here for $cipher"
            } elseif {!$v2 && ([CipherKeyLen $cipher] != $JET_KEY_LEN
                    || [dict get $encNode ns] ne $NS_AXOLOTL)} {
                set why "no XEP-0396 here for $cipher"
            } elseif {[xsearch $security -get @name] ne $cname} {
                # XEP-0391 §4: the <security/> names the content it keys; one
                # naming another is not this file's key.
                set why "the security element names another content"
            } elseif {$v2 && [lindex [set kt [$self OpenJet2 $sid $cname $cipher $encNode $from]] 0] ne "ok"} {
                set why [lindex $kt 1]
            } elseif {$v2} {
                set kt [lrange $kt 1 end]
            } elseif {[catch {$client omemo openKeyTransport $encNode $bare} kt]} {
                set why $kt
            } elseif {[dict get $kt status] ne "ok"} {
                set why "[dict get $kt status] [dict getdef $kt reason {}]"
            }
            if {$why eq "" && [dict getdef $kt trust ""] in {untrusted compromised}} {
                # The ratchet opened it, but from a device the user refused:
                # a file from it is refused as its messages are.
                set why "a device marked [dict get $kt trust]"
            }
            if {$why ne ""} {
                jlog inform "direct transfer $sid from $from: cannot open its JET key ($why)"
                $self AckIq $stanza
                $self SendTerminate $sid $from security-error
                return
            }
            dict set s jet 1
            dict set s jet_profile [expr {$v2 ? "v2" : "legacy"}]
            dict set s cipher $cipher
            dict set s key [dict get $kt key]
            dict set s iv [dict get $kt iv]
            dict set s omemo_device [dict getdef $kt device ""]
            dict set s omemo_trust [dict getdef $kt trust ""]
            # The opening device's key, as a message's row keeps it: the row
            # says untrusted_sender while the user does not trust it (omemo
            # senderUntrusted: not Usable, an undecided key without blind
            # trust or beside a verified one included), and such a file is
            # never fetched unasked.
            dict set s omemo_fp [dict getdef $kt fingerprint ""]
        }
        dict set s wiresize [expr {[dict get $s jet] ? $size + $GCM_TAG_LEN : $size}]
        # The transport: the wrapper when we have a channel, else IBB.
        set wrapped [xsearch $content transport -ns $NS_DC -get node]
        set ibb [xsearch $content transport -ns $NS_IBB -get node]
        set s5bNode [xsearch $content transport -ns $NS_S5B -get node]
        if {$wrapped ne "" && [$self HaveDataChannel]
                && [::jinglesdp::unwrap_transport $wrapped] ne ""} {
            # A sealed DTLS fingerprint is opened now, before any row: one
            # that will not open, or a plain one from a device that
            # advertises sealing, ends the offer security-error (the
            # sender's cue to upload instead).
            set seal [$self SealWanted $from]
            set opened [$self OpenSealed $sid $jingle $from $seal]
            if {[lindex $opened 0] ne "ok"} {
                jlog inform "direct transfer $sid from $from refused: [lindex $opened 1]"
                $self AckIq $stanza
                $self SendTerminate $sid $from security-error
                return
            }
            lassign $opened - jingle verified
            dict set s seal [expr {$seal || $verified ne ""}]
            lassign $verified dev - trust
            dict set s dtls_device $dev
            dict set s dtls_trust $trust
            dict set s transport datachannel
            dict set s offer $jingle
        } elseif {[$self S5bUsable $s5bNode]} {
            dict set s transport socks5
            dict set s s5b_sid [xsearch $s5bNode -get @sid]
            dict set s s5b_remote [$self S5bParseCandidates $s5bNode]
        } elseif {$ibb ne "" && [xsearch $ibb -get @sid] ne ""} {
            dict set s transport ibb
            dict set s ibb_sid [xsearch $ibb -get @sid]
            dict set s ibb_block [ibb_answer_block [xsearch $ibb -get @block-size] $IBB_BLOCK]
        } else {
            $self AckIq $stanza
            $self SendTerminate $sid $from unsupported-transports
            return
        }
        dict set Sessions $sid $s
        $self AckIq $stanza
        # The start of this very file from an earlier session with this
        # peer, kept for a resume: the accept asks for the rest (<range/>).
        $self TakePartial $sid
        # The row, then the transfer the host sees it through.
        set att [ShareAttachment -name $name -size $size -mime $mime]
        dict set att url ""
        dict set att p2p 1
        dict set att p2p_sid $sid
        # XEP-0264: the offer's thumbnail, drawn now when its bytes are kept
        # already, else asked of the offerer once the row exists
        # (OnThumbnail): at once when the autofetch policy admits the
        # offerer, else only when the offer is accepted (Accept), as asking
        # tells the offerer this device is here and looking.
        set thumb [$self OfferedThumbnail $fileNode $s]
        if {$thumb ne ""} {
            dict set att thumb_width [dict get $thumb width]
            dict set att thumb_height [dict get $thumb height]
            set kept [$client bob get [dict get $thumb cid]]
            if {$kept ne {}} {
                set uri [thumb_data_uri [dict get $thumb mime] [lindex $kept 1]]
                if {$uri ne ""} { dict set att thumb $uri; set thumb "" }
            }
        }
        set enc [expr {[dict get $s jet] ? "omemo" : ""}]
        if {[dict get $s jet]} { dict set att name_unauthenticated 1 }
        set ts [$client message insert_p2p_offer -chat [dict get $s chat] -from $from \
            -att $att -encryption $enc -sender_fp [dict get $s omemo_fp]]
        dict set Sessions $sid row_ts $ts
        dict set RowBySid $sid [list [dict get $s chat] $ts $from]
        $self KeepOffer $sid
        if {$thumb ne ""} {
            dict set Sessions $sid thumb_fetch [list [dict get $thumb cid] [dict get $thumb mime]]
            if {[$client file AutofetchAllowed $from]} { $self FetchThumbnail $sid }
        }
        # Its first <Update> already says `offered`, never `active`.
        set id [$client file p2p_open -direction download -state offered \
            -transport [$self TransportName [dict get $s transport]] \
            -peer $from -total $size -sid $sid -message $ts -chat [dict get $s chat]]
        dict set Sessions $sid transfer_id $id
        # No offer is accepted by itself, whoever sent it and
        # whatever the autofetch policy says: the accept stands a transport
        # up (a data channel's ICE, SOCKS5 candidates and dials), which
        # tells the sender this device's addresses, so it is the user's tap
        # (`file accept`). An HTTP file's auto-download is another path.
        dict set Sessions $sid state offered
        dict set Sessions $sid offer_timer \
            [tacky::clock after [$self OfferTtlMs] [mymethod OnOfferExpired $sid]]
    }

    # Whether one more incoming session from $from fits under
    # INCOMING_PER_PEER and INCOMING_MAX.
    method IncomingRoom {from} {
        set bare [jid norm [jid bare $from]]
        set all 0
        set peer 0
        dict for {sid s} $Sessions {
            if {[dict get $s initiator]} continue
            incr all
            if {[jid norm [jid bare [dict get $s peer]]] eq $bare} { incr peer }
        }
        return [expr {$peer < $INCOMING_PER_PEER && $all < $INCOMING_MAX}]
    }

    # Ask the offerer for its offer's thumbnail (modules/bob.tcl, fetch), once.
    method FetchThumbnail {sid} {
        set s [dict get $Sessions $sid]
        if {[dict get $s thumb_fetch] eq ""} return
        lassign [dict get $s thumb_fetch] cid mime
        dict set Sessions $sid thumb_fetch ""
        $client bob fetch [dict get $s peer] $cid \
            [mymethod OnThumbnail [dict get $s chat] [dict get $s row_ts] $mime]
    }

    # {cid mime width height} of the XEP-0264 thumbnail an offer names by a
    # cid, or "": none, one that is not a cid, a type we would not draw, or
    # an offer under JET (whose picture must not cross the server in clear,
    # which the fetch would make it).
    method OfferedThumbnail {fileNode s} {
        if {[dict get $s jet]} { return "" }
        set t [xsearch $fileNode thumbnail -ns $NS_THUMBS -get node]
        if {$t eq ""} { return "" }
        set uri [xsearch $t -get @uri]
        set mime [string tolower [xsearch $t -get @media-type]]
        if {![regexp {^cid:(.+)$} $uri -> cid] || ![::tacky::bob::valid $cid] || ![is_thumb_mime $mime]} {
            return ""
        }
        set out [dict create cid $cid mime $mime width 0 height 0]
        foreach k {width height} {
            set v [xsearch $t -get @$k]
            if {[::tacky::xmpp::isint $v] && $v > 0 && $v < 100000} { dict set out $k $v }
        }
        return $out
    }

    # The offer's thumbnail came back checked (modules/bob.tcl, fetch): onto
    # its row, which may have outlived the session.
    method OnThumbnail {chat ts mime blob} {
        if {$blob eq {}} return
        set uri [thumb_data_uri $mime [lindex $blob 1]]
        if {$uri eq ""} return
        catch {$client message MarkP2pThumb -chat $chat -timestamp $ts -thumb $uri}
    }

    # The offer ran out here first. offer_timeout is each installation's
    # own, so the sender may still be waiting (its timeout longer than
    # ours plus the slack): the session ends `timeout`, as the sender's
    # own clock would end it, never `decline`, so the sender sends the
    # file through the server (HandleSessionTerminate: `timeout` in state
    # `offering` falls back) and our row says `expired`: a decline here
    # would lose the file.
    method OnOfferExpired {sid} {
        if {![dict exists $Sessions $sid]} return
        if {[dict get $Sessions $sid state] ne "offered"} return
        dict set Sessions $sid offer_timer ""
        $self Fail $sid expired timeout 0
    }

    # accept -sid SID (through `file accept -id`): stand the transport up.
    method accept {args} {
        array set opts {-sid ""}
        array set opts $args
        set sid $opts(-sid)
        if {![dict exists $Sessions $sid]} { error "no such transfer" }
        if {[dict get $Sessions $sid state] ne "offered"} return
        $self Accept $sid
    }

    # decline -sid SID (through `file decline -id`).
    method decline {args} {
        array set opts {-sid ""}
        array set opts $args
        set sid $opts(-sid)
        if {![dict exists $Sessions $sid]} { error "no such transfer" }
        if {[dict get $Sessions $sid state] ne "offered"} return
        set s [dict get $Sessions $sid]
        $self SendTerminate $sid [dict get $s peer] decline
        $self EndRow $sid declined
        $client file p2pFail [dict get $s transfer_id] declined
        $self Teardown $sid
    }

    method Accept {sid} {
        set s [dict get $Sessions $sid]
        catch {tacky::clock after cancel [dict get $s offer_timer]}
        dict set Sessions $sid offer_timer ""
        dict set Sessions $sid state connecting
        # The transfer is under way from the user's tap on:
        # its <Update>s say `active`, not `offered`, so a host stops asking
        # for an accept. Every transport goes through here.
        $client file p2pState [dict get $s transfer_id] active
        $self FetchThumbnail $sid
        $self ArmConnectTimer $sid
        if {[catch {$self OpenPart $sid} err]} {
            $self Fail $sid "cannot write: $err" failed-application 0
            return
        }
        switch -- [dict get $s transport] {
            datachannel {
                # The data channel the offer came with may be gone since: the
                # account's connections went through a proxy (account.tcl
                # RouteChanged), which ICE over UDP would go around. IBB is
                # asked for in its place.
                if {![$self HaveDataChannel]} {
                    $self ReplaceWithIbb $sid
                    return
                }
                $client extdisco fetch -command [mymethod StartAnswer $sid]
            }
            ibb {
                # The handler first, so the peer's <open/> that follows the
                # accept is expected; then the accept, echoing its transport.
                $self IbbStartReceiving $sid
                if {![dict exists $Sessions $sid]} return
                $self ShipAccept $sid [j transport -ns $NS_IBB \
                    -block-size [dict get $s ibb_block] -sid [dict get $s ibb_sid]]
            }
            socks5 {
                # Our candidates in the accept, then the peer's tried.
                $self S5bOffer $sid accept
            }
        }
    }

    # An offer accepted over a data channel we may no longer use: the
    # responder asks for IBB with a transport-replace, which XEP-0166 lets
    # either party send while the session is pending (§5.1, §7.2.15), and
    # sends its session-accept, over IBB, once the initiator's
    # transport-accept comes (HandleTransportAccept). A refusal, an error
    # (a sender that takes no replace from its responder) or no IBB here
    # ends the session unsupported-transports, the sender's cue for its
    # own fallback (an upload, for us).
    method ReplaceWithIbb {sid {why "no data channel through the proxy"}} {
        if {![$self HaveIbb]} {
            $self Fail $sid "$why, and no IBB in this build" unsupported-transports 0
            return
        }
        jlog inform "direct transfer $sid: $why; asking for IBB"
        set s [dict get $Sessions $sid]
        dict set Sessions $sid transport ibb
        dict set Sessions $sid offer ""
        dict unset Sessions $sid pending_candidates
        dict set Sessions $sid ibb_sid [$self NewSid]
        dict set Sessions $sid ibb_block $IBB_BLOCK
        dict set Sessions $sid state replacing
        $client file p2pTransport [dict get $s transfer_id] ibb
        $self IbbStartReceiving $sid
        if {![dict exists $Sessions $sid]} return
        set jingle [j jingle -ns $NS_JINGLE -action transport-replace -sid $sid \
                -initiator [dict get $s peer] {
            j content -creator initiator -name [dict get $s content_name] {
                j #as-is [$self IbbTransportNode $sid]
            }
        }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle \
            -command [mymethod OnReplaceAck $sid]
    }

    method OnReplaceAck {sid stanza} {
        if {![dict exists $Sessions $sid]} return
        if {[xsearch $stanza -get @type] ne "error"} return
        if {[dict get $Sessions $sid initiator] || [dict get $Sessions $sid state] ne "replacing"} return
        $self Fail $sid "the peer took no IBB in place of the data channel" unsupported-transports 0
    }

    # The account's connections now go through a proxy (account.tcl
    # RouteChanged): every session on a data channel ends
    # connectivity-error, as calls do, since its ICE over UDP would go on
    # around the proxy -- a send then goes by upload (the fallback), and
    # the sender of one we receive falls back as it does. An offer still
    # waiting for its accept has no pc and has given nothing away; it
    # stays, and its accept asks for IBB (ReplaceWithIbb).
    method EndDataChannels {why} {
        dict for {sid s} $Sessions {
            # A file already confirmed has nothing left to send.
            if {[dict get $s state] eq "done"} continue
            # A SOCKS5 transport set up without the proxy dials and listens
            # around it as ICE would; one set up through it stays.
            if {[dict get $s transport] eq "socks5"} {
                if {[dict get $s s5b_route] ne "" || [dict get $s state] eq "offered"} continue
            } elseif {[dict get $s transport] ne "datachannel"} continue
            if {[dict get $s direction] eq "recv" && ![dict get $s initiator]
                    && [dict get $s state] eq "offered"} continue
            $self Fail $sid $why connectivity-error [expr {[dict get $s direction] eq "send"}]
        }
    }

    # The responder's pc: the offer applied, the answer generated (by the
    # backend for `autoAnswer`, else asked for), candidates drained.
    method StartAnswer {sid iceServers} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        # -initiator names the author of the content map (jinglesdp): the
        # offer is the initiator's, and an answer read by the initiator the
        # responder's (-initiator 0 at the session-accept and the
        # transport-accept). A data-channel m-line carries no direction, so
        # the flag changed nothing here while it was inverted.
        if {[catch {::jinglesdp::to_sdp [dict get $s offer] -initiator 1} sdp]} {
            $self Fail $sid "malformed session-initiate: $sdp" failed-application 0
            return
        }
        # ice_relay_only with no TURN service: an offer we receive asks for
        # IBB in its place, as through a proxy (ReplaceWithIbb); any other
        # answer (a retry, a file asked for again) fails, the sender's cue
        # for its own fallback.
        if {[set iceServers [$self RelayServers $sid $iceServers]] eq "-"} {
            set why "ice_relay_only and no TURN service for a data channel"
            if {[dict get $s direction] eq "recv" && [dict get $s state] eq "connecting"
                    && ![dict get $s replacing_dc]} {
                $self ReplaceWithIbb $sid $why
            } else {
                $self Fail $sid $why failed-transport 0
            }
            return
        }
        if {[catch {$self CreatePc $sid $iceServers} err]} {
            $self Fail $sid "media: $err" failed-transport 0
            return
        }
        set pc [dict get $Sessions $sid pc]
        ::tacky::media setRemoteDescription $pc -sdp $sdp -type offer
        if {![dict exists $Sessions $sid]} return
        if {![::tacky::media capability autoAnswer]} {
            ::tacky::media setLocalDescription $pc -type answer
            if {![dict exists $Sessions $sid]} return
        }
        $self DrainCandidates $sid
    }

    # The session-accept: the description echoed, our transport.
    method ShipAccept {sid transportNode} {
        set s [dict get $Sessions $sid]
        set me [$client cget -jid]
        set cname [dict get $s content_name]
        set jingle [j jingle -ns $NS_JINGLE -action session-accept -sid $sid \
                -responder $me {
            j content -creator initiator -senders [dict get $s senders] -name $cname {
                j #as-is [$self AcceptDescription $s]
                j #as-is $transportNode
            }
        }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle \
            -command [mymethod OnAcceptAck $sid]
    }

    method OnAcceptAck {sid stanza} {
        if {![dict exists $Sessions $sid]} return
        if {[xsearch $stanza -get @type] ne "error"} {
            # Our accept of a request, over IBB: we hold the file, so the
            # stream is ours to open, now that the requester has the accept.
            set s [dict get $Sessions $sid]
            if {[dict get $s direction] eq "send" && [dict get $s transport] eq "ibb"
                    && [dict get $s state] eq "connecting"} {
                $self IbbStartSending $sid
            }
            return
        }
        $self Fail $sid "session-accept rejected" "" 0
    }

    # The description a session-accept echoes: the offer's, with a <range/>
    # added to its <file/> when we resume it.
    method AcceptDescription {s} {
        set desc [dict get $s desc]
        set off [dict get $s range_offset]
        if {$off <= 0 || [dict get $s direction] ne "recv"} { return $desc }
        set kids {}
        foreach k [dict get $desc children] {
            if {[dict get $k tag] eq "file"} {
                dict lappend k children [j range -ns $NS_FT -offset $off]
            }
            lappend kids $k
        }
        dict set desc children $kids
        return $desc
    }

    # =========================================================================
    # Asking again (XEP-0234 §5, senders=responder) and resuming (§6, <range/>)
    # =========================================================================
    #
    # A received offer that named a hash we compute is remembered with its
    # row (module state p2p_offer: the offering device, the file's name,
    # size, type and hashes), and a plain file we sent with its row
    # (p2p_sent, under the receiver's bare JID and the wire's sha-256, with
    # the full JID it went to). When
    # the transfer of such an offer ends without the file -- declined,
    # cancelled, failed, expired -- the host may ask the offering device for
    # it again (`file request_direct`, Request): a session-initiate with
    # senders=responder whose <file/> names the hashes. The device serves
    # it only from p2p_sent -- a file it sent to that same full JID (not
    # another resource of the account: anyone the peer's server lets speak
    # as one would otherwise have it), still at its path and still hashing
    # to what was asked -- and answers
    # anything else with cancel and <file-not-available/>; nothing else of
    # its disk can be named. A JET file is neither remembered nor served
    # (its bytes were under a key of that session only).
    #
    # A plain receive that fails after its first bytes keeps its .part
    # (p2p_partial, under the peer's bare JID, the hash and the size; at
    # most PARTIALS_MAX, the oldest dropped) unless the peer or the user
    # ended it or the bytes did not verify. The next offer or request of
    # the same file from that JID takes it: the accept, or the request,
    # carries <range offset=N/>, and the sender starts at N. The whole file
    # is verified at the end as ever.

    # Request -chat CHAT -timestamp TS: ask the device that offered the
    # row's file for it again. Answers the transfer's id, or an error
    # saying why not.
    method Request {args} {
        array set opts {-chat "" -timestamp ""}
        array set opts $args
        set chat $opts(-chat)
        set ts $opts(-timestamp)
        set info [$self StateGet p2p_offer "$chat|$ts"]
        if {$info eq ""} { error "no direct offer to ask again for" }
        dict for {other os} $Sessions {
            if {[dict get $os chat] eq $chat && [dict get $os row_ts] eq $ts} {
                error "a transfer of it is in progress"
            }
        }
        set peer [dict get $info peer]
        set size [dict get $info size]
        set transports [$self Transports $peer $size]
        if {[llength $transports] == 0} {
            error "the offering device is not online, or offers no transport we can use"
        }
        set sid [$self NewSid]
        set s [$self NewSession $sid $peer 1 recv]
        dict set s senders responder
        dict set s chat $chat
        dict set s row_ts $ts
        dict set s name [dict get $info name]
        dict set s size $size
        dict set s mime [dict get $info mime]
        dict set s offered_hashes [dict get $info hashes]
        dict set s wiresize $size
        dict set s transports $transports
        dict set s transport [lindex $transports 0]
        dict set s seal [$self SealWanted $peer]
        dict set Sessions $sid $s
        dict set RowBySid $sid [list $chat $ts $peer]
        $self TakePartial $sid
        if {[catch {$self OpenPart $sid} err]} {
            dict unset Sessions $sid
            error "cannot write: $err"
        }
        set id [$client file p2p_open -direction download \
            -transport [$self TransportName [dict get $s transport]] \
            -peer $peer -total $size -sid $sid -message $ts -chat $chat]
        dict set Sessions $sid transfer_id $id
        catch {$client message MarkP2pRetry -chat $chat -timestamp $ts -sid $sid}
        $self ArmConnectTimer $sid
        dict set Sessions $sid state offering
        if {[dict get $s transport] eq "datachannel"} {
            $client extdisco fetch -command [mymethod StartOffer $sid]
        } elseif {[dict get $s transport] eq "socks5"} {
            dict set Sessions $sid content_name file
            $self S5bOffer $sid initiate
        } else {
            dict set Sessions $sid ibb_sid [$self NewSid]
            dict set Sessions $sid content_name file
            $self IbbStartReceiving $sid
            if {[dict exists $Sessions $sid]} {
                $self ShipInitiate $sid [$self IbbTransportNode $sid]
            }
        }
        return $id
    }

    # A session-initiate with senders=responder: the peer asks for a file.
    method HandleRequest {stanza jingle sid from content fileNode} {
        set bare [jid norm [jid bare $from]]
        set cname [xsearch $content -get @name]
        set found ""
        foreach pair [hash_nodes $fileNode] {
            lassign $pair algo value
            if {$algo ne "sha-256"} continue
            set found [$self StateGet p2p_sent "$bare|sha-256|$value"]
            if {$found ne ""} { set want $value; break }
        }
        # Asked by the very device it was sent to (an entry from before the
        # device was kept names none, and is served to nobody), held, at its
        # path, the same bytes: only then is it served.
        if {$found ne "" && (![dict exists $found peer]
                || [jid norm [dict get $found peer]] ne [jid norm $from]
                || ![file isfile [dict get $found path]]
                || [$self WireHash $sid [dict get $found path]] ne $want)} {
            set found ""
        }
        if {$found eq "" || [llength [xsearch $content security -ns $NS_JET]] > 0} {
            jlog inform "direct transfer $sid: $from asked for a file we do not hold for it"
            $self AckIq $stanza
            $self SendTerminate $sid $from cancel [j file-not-available -ns $NS_FT_ERR]
            return
        }
        set s [$self NewSession $sid $from 0 send]
        dict set s senders responder
        dict set s content_name $cname
        dict set s desc [xsearch $content description -ns $NS_FT -get node]
        dict set s chat [dict get $found chat]
        dict set s row_ts [dict get $found ts]
        dict set s name [dict get $found name]
        dict set s mime [dict get $found mime]
        dict set s path [dict get $found path]
        dict set s wirepath [dict get $found path]
        dict set s size [file size [dict get $found path]]
        dict set s wiresize [dict get $s size]
        dict set s wire_hash $want
        set wrapped [xsearch $content transport -ns $NS_DC -get node]
        set ibb [xsearch $content transport -ns $NS_IBB -get node]
        set s5bNode [xsearch $content transport -ns $NS_S5B -get node]
        if {$wrapped ne "" && [$self HaveDataChannel]
                && [::jinglesdp::unwrap_transport $wrapped] ne ""} {
            set seal [$self SealWanted $from]
            set opened [$self OpenSealed $sid $jingle $from $seal]
            if {[lindex $opened 0] ne "ok"} {
                jlog inform "direct transfer $sid: $from's request refused: [lindex $opened 1]"
                $self AckIq $stanza
                $self SendTerminate $sid $from security-error
                return
            }
            lassign $opened - jingle verified
            dict set s seal [expr {$seal || $verified ne ""}]
            lassign $verified dev - trust
            dict set s dtls_device $dev
            dict set s dtls_trust $trust
            dict set s transport datachannel
            dict set s offer $jingle
        } elseif {[$self S5bUsable $s5bNode]} {
            dict set s transport socks5
            dict set s s5b_sid [xsearch $s5bNode -get @sid]
            dict set s s5b_remote [$self S5bParseCandidates $s5bNode]
        } elseif {$ibb ne "" && [xsearch $ibb -get @sid] ne "" && [$self HaveIbb]} {
            dict set s transport ibb
            dict set s ibb_sid [xsearch $ibb -get @sid]
            dict set s ibb_block [ibb_answer_block [xsearch $ibb -get @block-size] $IBB_BLOCK]
        } else {
            $self AckIq $stanza
            $self SendTerminate $sid $from unsupported-transports
            return
        }
        dict set Sessions $sid $s
        $self AckIq $stanza
        $self TakeRange $sid $fileNode
        set id [$client file p2p_open -direction upload \
            -transport [$self TransportName [dict get $s transport]] \
            -peer $from -total [dict get $s size] -path [dict get $s path] -sid $sid \
            -message [dict get $s row_ts] -chat [dict get $s chat]]
        dict set Sessions $sid transfer_id $id
        jlog inform "direct transfer $sid: $from asked again for [dict get $s name]; sending it"
        dict set Sessions $sid state connecting
        $self ArmConnectTimer $sid
        switch -- [dict get $s transport] {
            datachannel { $client extdisco fetch -command [mymethod StartAnswer $sid] }
            socks5 { $self S5bOffer $sid accept }
            ibb {
                # The accept first; its ack opens our stream (OnAcceptAck).
                $self ShipAccept $sid [j transport -ns $NS_IBB \
                    -block-size [dict get $s ibb_block] -sid [dict get $s ibb_sid]]
            }
        }
    }

    # The offer of a received session, kept with its row for Request when it
    # named a hash we compute and is not under JET.
    method KeepOffer {sid} {
        set s [dict get $Sessions $sid]
        if {[dict get $s jet] || [dict get $s row_ts] eq ""} return
        set hashes [dict get $s offered_hashes]
        if {[hash_check $hashes ""] eq "unknown"} return
        $self StatePut p2p_offer "[dict get $s chat]|[dict get $s row_ts]" \
            [dict create peer [dict get $s peer] name [dict get $s name] size [dict get $s size] \
                mime [dict get $s mime] hashes $hashes ts [dict get $s row_ts]]
        $self StateTrim p2p_offer $OFFER_MAX
    }

    # A plain file we sent, for a request from its receiver (HandleRequest).
    method KeepSent {sid} {
        set s [dict get $Sessions $sid]
        if {[dict get $s wire_hash] eq ""} return
        set key "[jid norm [jid bare [dict get $s peer]]]|sha-256|[dict get $s wire_hash]"
        $self StatePut p2p_sent $key [dict create path [dict get $s path] chat [dict get $s chat] \
            ts [dict get $s row_ts] name [dict get $s name] mime [dict get $s mime] \
            peer [dict get $s peer]]
        $self StateTrim p2p_sent $SENT_MAX
    }

    # The resume key of a receive: the peer's bare JID, a hash of the file
    # we compute, the wire size; "" when there is none or under JET.
    method ResumeKey {sid} {
        set s [dict get $Sessions $sid]
        if {[dict get $s jet]} { return "" }
        foreach pair [dict get $s offered_hashes] {
            lassign $pair algo value
            if {$algo in [hash_algos]} {
                return "[jid norm [jid bare [dict get $s peer]]]|$algo|$value|[dict get $s wiresize]"
            }
        }
        return ""
    }

    # A kept start of this file, taken by the session: its .part, the count,
    # the offset its <range/> asks from.
    method TakePartial {sid} {
        set key [$self ResumeKey $sid]
        dict set Sessions $sid resume_key $key
        if {$key eq ""} return
        set part [$self StateGet p2p_partial $key]
        if {$part eq ""} return
        $self StateDrop p2p_partial $key
        if {![file isfile $part]} return
        set n [file size $part]
        if {$n <= 0 || $n >= [dict get $Sessions $sid wiresize]} {
            catch {file delete -- $part}
            return
        }
        dict set Sessions $sid part $part
        dict set Sessions $sid received $n
        dict set Sessions $sid range_offset $n
    }

    # A receive that failed after its first bytes keeps them for a resume,
    # unless it was ended on purpose or its bytes were refused.
    method MaybeKeepPartial {sid why} {
        set s [dict get $Sessions $sid]
        set key [dict get $s resume_key]
        if {$key eq "" || [dict get $s part] eq "" || ![file isfile [dict get $s part]]} return
        if {$why in {cancelled declined unconfirmed "checksum mismatch" "more bytes than announced"}
                || [string match "cannot *" $why]} return
        catch {close $Fd($sid)}
        unset -nocomplain Fd($sid)
        if {[file size [dict get $s part]] <= 0} return
        dict set Sessions $sid keep_part 1
        $self StatePut p2p_partial $key [dict get $s part]
        # At most PARTIALS_MAX starts are kept; the oldest go, files and all.
        set all [$self StateList p2p_partial]
        if {[dict size $all] > $PARTIALS_MAX} {
            set aged {}
            dict for {k p} $all {
                lappend aged [list [expr {[file exists $p] ? [file mtime $p] : 0}] $k $p]
            }
            foreach e [lrange [lsort -integer -index 0 $aged] 0 end-$PARTIALS_MAX] {
                lassign $e - k p
                catch {file delete -- $p}
                $self StateDrop p2p_partial $k
            }
        }
    }

    # Module state of this account (the store's), text values.
    method StateGet {module key} {
        if {[catch {[$client store] module_get_text [$client account_id] $module $key} v]} { return "" }
        return $v
    }
    method StatePut {module key value} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $module $key $value]]}
    }
    method StateDrop {module key} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] $module $key]]}
    }
    method StateList {module} {
        set out [dict create]
        if {[catch {[$client store] module_prefix [$client account_id] $module} rows]} { return $out }
        foreach {k v} $rows { dict set out $k [encoding convertfrom utf-8 $v] }
        return $out
    }
    # The oldest (by row timestamp) past $max go.
    method StateTrim {module max} {
        set all [$self StateList $module]
        if {[dict size $all] <= $max} return
        set aged {}
        dict for {k v} $all {
            set ts [dict getdef $v ts 0]
            if {![::tacky::xmpp::isint $ts]} { set ts 0 }
            lappend aged [list $ts $k]
        }
        # By number: a row timestamp is microseconds, and a seeded or old
        # entry's ts may be shorter (or 0), which sorts wrongly as a string.
        foreach e [lrange [lsort -integer -index 0 $aged] 0 end-$max] {
            $self StateDrop $module [lindex $e 1]
        }
    }

    # =========================================================================
    # The Jingle IQs (dispatched by calls.tcl)
    # =========================================================================

    # Whether a Jingle IQ is ours: a session we hold, or an initiate with
    # a file-transfer description.
    method ClaimsJingle {jingle sid from} {
        if {[dict exists $Sessions $sid]} { return 1 }
        if {[xsearch $jingle -get @action] ne "session-initiate"} { return 0 }
        return [expr {[llength [xsearch $jingle content description -ns $NS_FT]] > 0}]
    }

    # Whether a session-initiate of $sid from $from was read here within
    # SEEN_INITIATE_MS; this one is remembered either way. A sid is the
    # initiator's, never reused: one seen again is a replay, such as a JET
    # secret (bound to our bare JID, not to this device) sent again from
    # the server's copy. Another of our devices, which never saw the
    # first, is not protected by this (docs/proposals/jet-omemo-2.md §8).
    method SeenInitiate {sid from {remember 1}} {
        set now [tacky::clock milliseconds]
        set key "$sid|[jid norm $from]"
        set seen 0
        set kept {}
        foreach e $SeenInitiates {
            lassign $e k ms
            if {$now - $ms >= $SEEN_INITIATE_MS} continue
            if {$k eq $key} { set seen 1; continue }
            lappend kept $e
        }
        if {$remember} { lappend kept [list $key $now] }
        set SeenInitiates [lrange $kept end-[expr {$SEEN_INITIATES_MAX - 1}] end]
        return $seen
    }

    # Every action XEP-0166 §7.2 defines; anything else is bad-request.
    typevariable JINGLE_ACTIONS {
        content-accept content-add content-modify content-reject
        content-remove description-info security-info session-accept
        session-info session-initiate session-terminate transport-accept
        transport-info transport-reject transport-replace
    }

    # The actions a transfer drives have their handlers; the rest are
    # answered as XEP-0166 §7.2 has it, the way calls.tcl answers them for a
    # call, so a peer learns what became of its action instead of reading
    # a bare result as agreement: a transfer has its one content and takes
    # no other (content-add is rejected), who sends it is the offer's
    # (content-modify is answered with the current senders), removing it
    # leaves a session with nothing in it (content-remove ends it), and
    # nothing a transfer does rides in a description-info or security-info.
    method OnJingleIq {stanza jingle action sid from} {
        if {$action eq "session-initiate" && [$self SeenInitiate $sid $from 0]} {
            jlog inform "direct transfer $sid from $from: a session-initiate already read here is refused"
            $self IqError $stanza conflict
            return
        }
        if {$action ne "session-initiate"} {
            if {$action ni $JINGLE_ACTIONS} {
                $self IqError $stanza bad-request
                return
            }
            if {![$self PeerMatches $sid $from]} {
                $self IqError $stanza unknown-session
                return
            }
        }
        switch -- $action {
            session-initiate  { $self HandleSessionInitiate $stanza $jingle $sid $from }
            session-accept    { $self HandleSessionAccept $stanza $jingle $sid $from }
            session-info      { $self HandleSessionInfo $stanza $jingle $sid $from }
            session-terminate { $self HandleSessionTerminate $stanza $jingle $sid $from }
            transport-info    { $self HandleTransportInfo $stanza $jingle $sid $from }
            transport-replace { $self HandleTransportReplace $stanza $jingle $sid $from }
            transport-accept  { $self HandleTransportAccept $stanza $jingle $sid $from }
            transport-reject  { $self HandleTransportReject $stanza $jingle $sid $from }
            content-add {
                # §7.2.1: acknowledged, then rejected.
                $self AckIq $stanza
                $self SendContentAction $sid content-reject [$self ContentRefs $jingle] failed-application
            }
            content-modify {
                # §7.2.4: a content-modify restoring the current direction
                # is the refusal the XEP provides.
                $self AckIq $stanza
                $self SendContentAction $sid content-modify [$self ContentRefs $jingle] "" \
                    [dict get $Sessions $sid senders]
            }
            content-remove {
                # §7.2.6: the one content gone, the session is void and is
                # ended, as the peer's cancel would end it.
                $self AckIq $stanza
                $self Fail $sid cancelled cancel 0
            }
            description-info - security-info {
                # §7.2.5, §7.2.13: no payload of either is understood here.
                $self IqError $stanza unsupported-info
            }
            content-accept - content-reject {
                # Answers to a content-add, which a transfer never sends.
                $self IqError $stanza out-of-order
            }
            default           { $self IqError $stanza bad-request }
        }
    }

    # {creator name} of each content a peer's jingle names, the creator
    # `initiator` unless it says `responder`.
    method ContentRefs {jingle} {
        set out {}
        foreach c [dict get $jingle children] {
            if {[dict get $c tag] ne "content"} continue
            set name [xsearch $c -get @name]
            if {$name eq ""} continue
            set creator [xsearch $c -get @creator]
            if {$creator ne "responder"} { set creator initiator }
            lappend out [list $creator $name]
        }
        return $out
    }

    # A content-level action of ours naming $refs, with an optional
    # <reason/> and, for a content-modify, the senders it stands on.
    method SendContentAction {sid action refs {reason ""} {senders ""}} {
        set jingle [j jingle -ns $NS_JINGLE -action $action -sid $sid {
            foreach ref $refs {
                lassign $ref creator name
                if {$senders ne ""} {
                    j content -creator $creator -name $name -senders $senders
                } else {
                    j content -creator $creator -name $name
                }
            }
            if {$reason ne ""} {
                j reason { j $reason }
            }
        }]
        $client iq request -type set -to [dict get $Sessions $sid peer] -payload $jingle
    }

    # Candidates, inside the wrapper (or bare, from a peer that trickles
    # them so); buffered until the pc exists.
    method HandleTransportInfo {stanza jingle sid from} {
        $self AckIq $stanza
        if {[dict get $Sessions $sid transport] eq "socks5"} {
            $self HandleS5bInfo $sid $jingle
            return
        }
        set pc [dict get $Sessions $sid pc]
        xsearch $jingle content -script content {
            set name [xsearch $content -get @name]
            set transport [::jinglesdp::unwrap_transport \
                [lindex [xsearch $content transport -gather node] 0]]
            if {$transport eq ""} continue
            xsearch $transport candidate -script cand {
                if {[catch {::jinglesdp::CandidateToSdp $cand} value]} continue
                set full "candidate:$value"
                if {$pc eq "" || [dict get $Sessions $sid state] eq "offered"} {
                    set buffered [dict getdef $Sessions $sid pending_candidates {}]
                    if {[llength $buffered] >= $MAX_PENDING_CANDIDATES} continue
                    dict update Sessions $sid s {
                        dict lappend s pending_candidates [list $name $full]
                    }
                } else {
                    ::tacky::media addRemoteCandidate $pc -candidate $full -mid $name
                }
            }
        }
    }

    method DrainCandidates {sid} {
        if {![dict exists $Sessions $sid]} return
        set pc [dict get $Sessions $sid pc]
        foreach entry [dict getdef $Sessions $sid pending_candidates {}] {
            lassign $entry name full
            ::tacky::media addRemoteCandidate $pc -candidate $full -mid $name
        }
        dict unset Sessions $sid pending_candidates
    }

    # <checksum/> from the sender, <received/> from the receiver. A
    # checksum is only the receiving side's to hear; one that comes after
    # the last byte is what the file has been waiting for (Verify).
    # XEP-0166 §7.2.10: an empty session-info is a ping, acked; one whose
    # payload is not XEP-0234's <checksum/> or <received/> is refused
    # unsupported-info, as calls.tcl refuses one a call does not know.
    method HandleSessionInfo {stanza jingle sid from} {
        set kids [dict get $jingle children]
        if {[llength $kids] > 0} {
            set known 0
            foreach k $kids {
                if {[dict get $k ns] eq $NS_FT && [dict get $k tag] in {checksum received}} {
                    set known 1
                }
            }
            if {!$known} {
                $self IqError $stanza unsupported-info
                return
            }
        }
        $self AckIq $stanza
        set s [dict get $Sessions $sid]
        set checksum [xsearch $jingle checksum -ns $NS_FT -get node]
        if {$checksum ne ""} {
            if {[dict get $s direction] ne "recv"} return
            set hashes [hash_nodes [xsearch $checksum file -get node]]
            if {[llength $hashes] == 0} return
            dict set Sessions $sid remote_hashes $hashes
            if {[dict get $s state] eq "verifying"} { $self Verify $sid }
            return
        }
        if {[llength [xsearch $jingle received -ns $NS_FT]] > 0} {
            if {[dict get $s direction] eq "send" && [dict get $s state] in {active flushing}} {
                $self Done $sid 0
            }
        }
    }

    method HandleSessionTerminate {stanza jingle sid from} {
        $self AckIq $stanza
        set s [dict get $Sessions $sid]
        set reason [lindex [xsearch $jingle reason * -get tag] 0]
        if {$reason eq ""} { set reason cancel }
        if {[dict get $s state] eq "complete" || [dict get $s state] eq "done"} {
            $self Teardown $sid
            return
        }
        # Every byte is here and the sender is done with the session: the
        # file is judged on the hashes in hand, with nothing more to wait for.
        if {[dict get $s state] eq "verifying"} {
            dict set Sessions $sid peer_ended 1
            $self Verify $sid 1
            return
        }
        if {$reason eq "success" && [dict get $s direction] eq "send"
                && [dict get $s state] in {active flushing}} {
            $self Done $sid 1
            return
        }
        # The peer ended it: no terminate of ours goes back. The reason
        # reaches the host in its own words: `declined`, `cancelled`, and
        # `expired` for an offer still waiting for the tap that its sender
        # gave up on (`timeout`, the offer timeout: the sender sends the
        # file through the server instead).
        dict set Sessions $sid peer_ended 1
        set fallback [expr {$reason ni {decline cancel}}]
        set why [reason_word $reason]
        if {[dict get $s state] eq "offered" && $reason in {timeout expired}} { set why expired }
        $self Fail $sid $why "" $fallback
    }

    # The initiator wants another transport: IBB is the one we take. As
    # the initiator, a responder's IBB in place of the data channel we
    # offered, before its accept (ReplaceWithIbb on its side): taken when
    # the peer speaks IBB and the file is small enough for it (the
    # session's `transports`), the session-accept that follows starting
    # the stream as for an IBB offer.
    method HandleTransportReplace {stanza jingle sid from} {
        set s [dict get $Sessions $sid]
        if {[dict get $s initiator]} {
            # Crossing replaces (XEP-0166 §7.2.16): ours, in flight, is the
            # initiator's and wins; the responder's is refused tie-break,
            # and the responder takes ours (its own branch below, which
            # answers an initiator's replace whatever it asked meanwhile).
            if {[dict get $s state] eq "replacing"} {
                jlog inform "direct transfer $sid: the peer's transport-replace crossed ours; tie-break"
                $self IqError $stanza tie-break
                return
            }
            set ibb [xsearch $jingle content transport -ns $NS_IBB -get node]
            if {[dict get $s state] ne "offering" || [dict get $s direction] ne "send"
                    || [dict get $s transport] ne "datachannel"
                    || $ibb eq "" || [xsearch $ibb -get @sid] eq ""} {
                $self IqError $stanza out-of-order
                return
            }
            $self AckIq $stanza
            if {"ibb" ni [dict get $s transports] || ![$self HaveIbb]} {
                $self SendTransportVerdict $sid transport-reject $ibb
                return
            }
            jlog inform "direct transfer $sid: the peer asks for IBB in place of the data channel"
            $self DropPc $sid
            dict unset Sessions $sid pending_candidates
            dict set Sessions $sid transport ibb
            dict set Sessions $sid ibb_sid [xsearch $ibb -get @sid]
            dict set Sessions $sid ibb_block [ibb_answer_block [xsearch $ibb -get @block-size] $IBB_BLOCK]
            $client file p2pTransport [dict get $s transfer_id] ibb
            $self SendTransportVerdict $sid transport-accept [$self IbbTransportNode $sid]
            return
        }
        $self AckIq $stanza
        # A request's session (we hold the file, senders=responder) is not
        # moved: the requester asks again instead.
        if {[dict get $s senders] ne "initiator"} {
            $self SendTransportVerdict $sid transport-reject ""
            return
        }
        set content [lindex [xsearch $jingle content -gather node] 0]
        # A fresh data channel from the initiator (the one retry a libtacky
        # up to 1.3.3 sent): a new pc of ours, the new offer applied, the
        # answer as transport-accept.
        set wrapped [xsearch $content transport -ns $NS_DC -get node]
        if {$wrapped ne "" && [dict get $s state] ne "offered"} {
            if {![$self HaveDataChannel] || [::jinglesdp::unwrap_transport $wrapped] eq ""} {
                $self SendTransportVerdict $sid transport-reject ""
                return
            }
            set opened [$self OpenSealed $sid $jingle $from [dict get $s seal]]
            if {[lindex $opened 0] ne "ok"} {
                $self Fail $sid [lindex $opened 1] security-error 0
                return
            }
            set jingle [lindex $opened 1]
            jlog inform "direct transfer $sid: the peer replaces its data channel; answering the new one"
            $self DropPc $sid
            dict unset Sessions $sid pending_candidates
            if {[catch {$self RestartPart $sid} err]} {
                $self Fail $sid "cannot rewrite: $err" failed-application 0
                return
            }
            dict set Sessions $sid transport datachannel
            dict set Sessions $sid offer $jingle
            dict set Sessions $sid replacing_dc 1
            dict set Sessions $sid state connecting
            $self ArmConnectTimer $sid
            $client extdisco fetch -command [mymethod StartAnswer $sid]
            return
        }
        # SOCKS5 from the initiator (its data channel failed): our
        # candidates in the transport-accept, then the initiator's tried.
        set s5bNode [xsearch $content transport -ns $NS_S5B -get node]
        if {$s5bNode ne "" && [dict get $s state] ne "offered"} {
            if {![$self S5bUsable $s5bNode]} {
                $self SendTransportVerdict $sid transport-reject ""
                return
            }
            jlog inform "direct transfer $sid: the peer replaces its transport with SOCKS5"
            $self DropPc $sid
            dict unset Sessions $sid pending_candidates
            if {[catch {$self RestartPart $sid} err]} {
                $self Fail $sid "cannot rewrite: $err" failed-application 0
                return
            }
            dict set Sessions $sid transport socks5
            dict set Sessions $sid s5b_sid [xsearch $s5bNode -get @sid]
            dict set Sessions $sid s5b_remote [$self S5bParseCandidates $s5bNode]
            dict set Sessions $sid state connecting
            $self ArmConnectTimer $sid
            $client file p2pTransport [dict get $s transfer_id] socks5
            $self S5bOffer $sid transport-accept
            return
        }
        set ibb [xsearch $content transport -ns $NS_IBB -get node]
        if {$ibb eq "" || [xsearch $ibb -get @sid] eq "" || [dict get $s state] eq "offered"} {
            $self SendTransportVerdict $sid transport-reject $ibb
            return
        }
        $self DropPc $sid
        # The sender starts the bytes over on the new stream, from the
        # session's start (the <range/> offset its accept asked for, 0 for a
        # fresh transfer; OpenWire seeks there again), so the .part goes
        # back there too, as it does for a replaced data channel. Left as it
        # was, the bytes the dead channel had delivered would be counted
        # twice and the file refused past its size.
        if {[catch {$self RestartPart $sid} err]} {
            $self Fail $sid "cannot rewrite: $err" failed-application 0
            return
        }
        dict set Sessions $sid transport ibb
        dict set Sessions $sid ibb_sid [xsearch $ibb -get @sid]
        dict set Sessions $sid ibb_block [ibb_answer_block [xsearch $ibb -get @block-size] $IBB_BLOCK]
        dict set Sessions $sid state connecting
        $self ArmConnectTimer $sid
        $client file p2pTransport [dict get $s transfer_id] ibb
        $self IbbStartReceiving $sid
        if {![dict exists $Sessions $sid]} return
        $self SendTransportVerdict $sid transport-accept $ibb
    }

    # The answers to our transport-replace, and to nothing else: one that
    # answers no replace of ours (§7.2.15, §7.2.16) is out of order.
    method HandleTransportAccept {stanza jingle sid from} {
        set s [dict get $Sessions $sid]
        # Ours as the responder (ReplaceWithIbb): the accept, over IBB.
        if {![dict get $s initiator] && [dict get $s state] eq "replacing"
                && [dict get $s transport] eq "ibb"} {
            $self AckIq $stanza
            $self TakeIbbBlockSize $sid $jingle
            dict set Sessions $sid state connecting
            $self ArmConnectTimer $sid
            $self ShipAccept $sid [$self IbbTransportNode $sid]
            return
        }
        if {![dict get $s initiator] || [dict get $s state] ne "replacing"} {
            $self IqError $stanza out-of-order
            return
        }
        $self AckIq $stanza
        dict set Sessions $sid state connecting
        $self ArmConnectTimer $sid
        if {[dict get $s transport] eq "datachannel"} {
            # The peer's answer for our second pc, its seal opened first.
            set pc [dict get $s pc]
            set opened [$self OpenSealed $sid $jingle $from [dict get $s seal]]
            if {[lindex $opened 0] ne "ok"} {
                $self Fail $sid [lindex $opened 1] security-error 1
                return
            }
            set jingle [lindex $opened 1]
            if {$pc eq "" || [catch {::jinglesdp::to_sdp $jingle -initiator 0} sdp]} {
                $self Fail $sid "malformed transport-accept" failed-transport 1
                return
            }
            ::tacky::media setRemoteDescription $pc -sdp $sdp -type answer
            $self DrainCandidates $sid
            return
        }
        if {[dict get $s transport] eq "socks5"} {
            $self S5bTakeCandidates $sid $jingle
            $self S5bDialAll $sid
            return
        }
        $self TakeIbbBlockSize $sid $jingle
        $self IbbStartSending $sid
    }

    method HandleTransportReject {stanza jingle sid from} {
        set s [dict get $Sessions $sid]
        if {![dict get $s initiator] && [dict get $s state] eq "replacing"} {
            $self AckIq $stanza
            $self Fail $sid "the peer took no IBB in place of the data channel" unsupported-transports 0
            return
        }
        if {![dict get $s initiator] || [dict get $s state] ne "replacing"} {
            $self IqError $stanza out-of-order
            return
        }
        $self AckIq $stanza
        $self ReplaceRefused $sid "the peer rejected [$self TransportName [dict get $s transport]]"
    }

    method SendTransportVerdict {sid action transportNode} {
        set s [dict get $Sessions $sid]
        set jingle [j jingle -ns $NS_JINGLE -action $action -sid $sid {
            j content -creator initiator -name [dict get $s content_name] {
                if {$transportNode ne ""} { j #as-is $transportNode }
            }
        }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle
    }

    # =========================================================================
    # Sealed DTLS fingerprints
    # =========================================================================
    #
    # A data channel's DTLS fingerprint is sealed with OMEMO as a call's is
    # (calls.tcl, "OMEMO-verified DTLS", whose procs do the work): the
    # <fingerprint xmlns=dtls:0> inside the wrapped ice-udp transport becomes
    # one in the draft's namespace holding an OMEMO <encrypted/> whose
    # payload is the fingerprint text, so a server that swaps the
    # fingerprint in the signalling cannot sit in the middle of the DTLS
    # handshake. Where a call learns of the peer's device from JMI, a file
    # session asks the device's caps: one advertising NS_DTLS_SEAL seals its
    # own and is sealed for (SealWanted), whatever the chat's OMEMO switch,
    # and under JET too (defence in depth: the bytes are end-to-end already,
    # the session's metadata and the peer's addresses are not). A sealed
    # fingerprint from anyone is opened. A seal that will not open, one
    # from a device the user refused, a plain fingerprint (or none) from a
    # device that advertises sealing, a fingerprint both plain and sealed
    # from one, or seals by two devices, end the session security-error,
    # and a send goes by upload. The seal is OMEMO 2 (its envelope's <body/>)
    # to a device advertising JET-OMEMO 2 in a chat that writes OMEMO 2,
    # else OMEMO 0.3 as a call's.

    # Call $cont with $transportNode appended, its fingerprint sealed first
    # when the session seals and it is a data channel's. Keys still being
    # fetched hold it a step (SEAL_WAIT_STEPS of them); a seal that cannot
    # be made ends the session security-error.
    method WithSealed {sid transportNode cont {tries ""}} {
        if {![dict exists $Sessions $sid]} return
        if {$tries eq ""} { set tries $SEAL_WAIT_STEPS }
        if {![dict get $Sessions $sid seal] || [dict get $transportNode ns] ne $NS_DC} {
            {*}$cont $transportNode
            return
        }
        if {[catch {$self SealTransport $sid $transportNode} sealed opts]} {
            if {[dict get $opts -errorcode] eq "TACKY_OMEMO_NOT_READY" && $tries > 0} {
                tacky::clock after $SEAL_WAIT_STEP_MS \
                    [mymethod WithSealed $sid $transportNode $cont [expr {$tries - 1}]]
                return
            }
            set s [dict get $Sessions $sid]
            $self Fail $sid "cannot seal the DTLS fingerprint for [dict get $s peer]: $sealed" \
                security-error [expr {[dict get $s direction] eq "send"}]
            return
        }
        {*}$cont $sealed
    }

    # A webrtc-datachannel transport with the ice-udp transport inside it
    # sealed for the peer (calls.tcl jingle_seal_transport). Raises as
    # omemo encrypt does.
    method SealTransport {sid wrapped} {
        set peer [jid bare [dict get $Sessions $sid peer]]
        if {[$self SealProfile [dict get $Sessions $sid peer]] eq "v2"} {
            set cmd [list apply {{client peer text} {
                $client omemo encrypt_content $peer \
                    [list [j body -ns jabber:client -body $text]]
            }} $client $peer]
        } else {
            set cmd [list $client omemo encrypt $peer]
        }
        set kids {}
        foreach k [dict get $wrapped children] {
            if {[dict get $k tag] eq "transport" && [dict get $k ns] eq $NS_ICE} {
                set k [jingle_seal_transport $client $k $peer $cmd]
            }
            lappend kids $k
        }
        dict set wrapped children $kids
        return $wrapped
    }

    # The OMEMO profile a seal for $full goes under: v2 to a device that
    # advertises JET-OMEMO 2 (it speaks OMEMO 2) in a chat that writes it,
    # else legacy.
    method SealProfile {full} {
        if {[$self HaveJet2] && $NS_JET_OMEMO2 in [$self PeerFeatures $full]
                && ![catch {$client omemo ChatProfiles [jid bare $full]} cp]
                && "v2" in [dict get $cp profiles]} {
            return v2
        }
        return legacy
    }

    # A jingle from $from with the sealed fingerprints of its data-channel
    # transports opened (calls.tcl jingle_open_transport): {ok JINGLE
    # VERIFIED}, VERIFIED {device fingerprint trust} of the sealing device or
    # "" when nothing was sealed, or {failed WHY}. $seal: the session seals,
    # so a plain fingerprint fails it.
    method OpenSealed {sid jingle from seal} {
        set peer [jid bare $from]
        set verified ""
        set sealedAny 0
        set unsealed 0
        set contents {}
        foreach content [dict get $jingle children] {
            if {[dict get $content tag] eq "content"} {
                set ckids {}
                foreach w [dict get $content children] {
                    if {[dict get $w tag] eq "transport" && [dict get $w ns] eq $NS_DC} {
                        set wkids {}
                        foreach k [dict get $w children] {
                            if {[dict get $k tag] eq "transport" && [dict get $k ns] eq $NS_ICE} {
                                set sealedHere [expr {[xsearch $k fingerprint -ns $NS_OMEMO_DTLS -get node] ne ""}]
                                set plainHere [expr {[xsearch $k fingerprint -ns $::tacky_jingle::NS_DTLS -get node] ne ""}]
                                if {$sealedHere} { set sealedAny 1 }
                                if {$sealedHere && $plainHere && $seal} {
                                    return [list failed "a DTLS fingerprint came both plain and sealed"]
                                }
                                if {$sealedHere && !$plainHere && ![$self HaveSeal]} {
                                    return [list failed "a sealed DTLS fingerprint, and no OMEMO here to open it"]
                                }
                                set r [jingle_open_transport $client $k $peer]
                                if {[lindex $r 0] eq "failed"} { return $r }
                                lassign $r - k v
                                if {$v eq ""} {
                                    incr unsealed
                                } elseif {$verified ne "" && [lindex $v 0] != [lindex $verified 0]} {
                                    return [list failed "fingerprints sealed by two devices"]
                                } else {
                                    set verified $v
                                }
                            }
                            lappend wkids $k
                        }
                        dict set w children $wkids
                    }
                    lappend ckids $w
                }
                dict set content children $ckids
            }
            lappend contents $content
        }
        if {$verified ne "" && $unsealed} {
            return [list failed "a sealed fingerprint beside a transport not sealed"]
        }
        if {$seal && $verified eq ""} {
            return [list failed "the device advertises sealed DTLS but sent its fingerprint unsealed"]
        }
        dict set jingle children $contents
        if {$verified ne "" && [dict exists $Sessions $sid]} {
            dict set Sessions $sid seal 1
            dict set Sessions $sid dtls_device [lindex $verified 0]
            dict set Sessions $sid dtls_trust [lindex $verified 2]
        }
        if {$verified ne ""} {
            jlog debug "direct transfer $sid: DTLS fingerprint sealed by $peer's device [lindex $verified 0] ([lindex $verified 2])"
        }
        return [list ok $jingle $verified]
    }

    # =========================================================================
    # The data channel
    # =========================================================================

    method CreatePc {sid iceServers} {
        set pc $self/$sid
        # -sid and -emit are for the remote backend, whose events go out on
        # the calls module under this sid (JINGLE-FT.md §2.3).
        ::tacky::media createPeer $pc -command [mymethod OnMediaEvent $sid] \
            -ice-servers $iceServers -data 1 \
            -relay-only [dict getdef $Sessions $sid relay_only 0] \
            -sid $sid -emit [list $client emit calls]
        dict set Sessions $sid pc $pc
        return $pc
    }

    method DropPc {sid} {
        if {![dict exists $Sessions $sid]} return
        set pc [dict get $Sessions $sid pc]
        if {$pc ne ""} { catch {::tacky::media closePeer $pc} }
        dict set Sessions $sid pc ""
        dict set Sessions $sid channel_open 0
        # And the SOCKS5 transport's sockets, whichever is going away.
        $self S5bClose $sid
    }

    method OnMediaEvent {sid ev} {
        if {![dict exists $Sessions $sid]} return
        set type [dict get $ev type]
        if {$type ni {localDescription dataMessage dataLow}} {
            jlog debug "direct transfer $sid media event: [dict remove $ev pc]"
        }
        # A relay-only pc's (ice_relay_only): whatever its backend gathered
        # beside the relays never reaches the peer.
        set relay [dict getdef $Sessions $sid relay_only 0]
        switch -- $type {
            localDescription {
                set sdp [dict get $ev sdp]
                if {$relay} { set sdp [extdisco_relay_sdp $sdp] }
                $self OnLocalDescription $sid $sdp [dict get $ev sdpType]
            }
            iceCandidate {
                set cand [dict get $ev candidate]
                if {$relay && [set cand [extdisco_relay_candidate $cand]] eq ""} return
                $self OnLocalCandidate $sid $cand [dict get $ev mid]
            }
            connectionState { $self OnPcState $sid [dict get $ev state] }
            dataChannel {
                if {[dict get $ev state] eq "open"} {
                    $self OnChannelOpen $sid
                } else {
                    $self OnChannelClosed $sid
                }
            }
            dataMessage { $self OnBytes $sid [dict get $ev bytes] }
            dataLow     { $self OnLow $sid }
            error {
                if {[dict get $ev fatal]} {
                    $self OnTransportFailed $sid "media: [dict get $ev reason]"
                } else {
                    jlog inform "direct transfer $sid media warning: [dict get $ev reason]"
                }
            }
        }
    }

    # The offer or the answer: the content named by the SDP's mid, its
    # wrapped transport, shipped as the initiate or the accept.
    method OnLocalDescription {sid sdp sdpType} {
        set s [dict get $Sessions $sid]
        if {[catch {::jinglesdp::from_sdp $sdp -creator initiator \
                -initiator [dict get $s initiator]} jingle]} {
            $self Fail $sid "cannot read our own SDP: $jingle" failed-transport 1
            return
        }
        set content ""
        foreach c [xsearch $jingle content -gather node] {
            if {[llength [xsearch $c transport -ns $NS_DC]] > 0} { set content $c; break }
        }
        if {$content eq ""} {
            $self Fail $sid "our SDP carries no data channel" failed-transport 1
            return
        }
        set transport [xsearch $content transport -ns $NS_DC -get node]
        # The answer of a second data pc (the responder's, to a peer's
        # replaced data channel) is a transport-accept under the content
        # name the session already has (JINGLE-FT.md §9, T's addendum),
        # never a new accept; it goes out with its DTLS fingerprint sealed
        # when the session seals (WithSealed). We never offer a second one.
        if {[dict get $s replacing_dc]} {
            dict set Sessions $sid replacing_dc 0
            if {$sdpType eq "answer"} {
                $self WithSealed $sid $transport [mymethod SendTransportVerdict $sid transport-accept]
            }
            return
        }
        if {$sdpType eq "offer"} {
            dict set Sessions $sid content_name [xsearch $content -get @name]
            $self WithSealed $sid $transport [mymethod ShipInitiate $sid]
        } elseif {$sdpType eq "answer"} {
            # The responder answers under the initiator's content name.
            $self WithSealed $sid $transport [mymethod ShipAccept $sid]
        }
    }

    method OnLocalCandidate {sid cand mid} {
        set s [dict get $Sessions $sid]
        set value $cand
        if {[string match "candidate:*" $value]} { set value [string range $value 10 end] }
        set candNode [::jinglesdp::BuildCandidate $value]
        if {$candNode eq ""} return
        set cname [dict get $s content_name]
        if {$cname eq ""} { set cname $mid }
        set inner [j transport -ns $NS_ICE { j #as-is $candNode }]
        set jingle [j jingle -ns $NS_JINGLE -action transport-info -sid $sid {
            j content -creator initiator -name $cname {
                j #as-is [::jinglesdp::wrap_transport $inner]
            }
        }]
        if {[dict get $s initiator]} {
            dict set jingle attrs initiator [$client cget -jid]
        } else {
            dict set jingle attrs responder [$client cget -jid]
        }
        $client iq request -type set -to [dict get $s peer] -payload $jingle
    }

    # A transport that ends while this side is `flushing` (every byte handed
    # over, the checksum out, the receipt awaited) is not a failure: the
    # receiver closes its pc right after its `received` and its terminate,
    # and the DTLS close reaches us directly while those two stanzas take
    # the server's road, so the close is usually seen first. The receiver's
    # word decides (success, or a cancel that ends the row without an
    # upload); the grace timer SentEverything arms is the floor.
    method OnPcState {sid state} {
        if {$state in {failed closed} && [$self AllSent $sid]} {
            $self SentEverything $sid
            return
        }
        switch -- $state {
            failed {
                if {[dict get $Sessions $sid state] eq "flushing"} {
                    jlog debug "direct transfer $sid: peer connection failed while flushing; waiting for the receipt"
                    return
                }
                $self OnTransportFailed $sid "ICE failed"
            }
            closed {
                if {[dict get $Sessions $sid state] ni {complete done flushing verifying}} {
                    $self OnTransportFailed $sid "peer connection closed"
                }
            }
        }
    }

    method OnChannelOpen {sid} {
        set s [dict get $Sessions $sid]
        if {[dict get $s channel_open]} return
        dict set Sessions $sid channel_open 1
        dict set Sessions $sid state active
        $self ArmStallTimer $sid
        # The side that holds the file sends: the initiator of an offer, the
        # responder to a request (senders=responder).
        if {[dict get $s direction] eq "send"} {
            if {[catch {$self OpenWire $sid} err]} {
                $self Fail $sid "cannot read the file: $err" failed-application 1
                return
            }
            dict set Sessions $sid window 0
            $self Pump $sid
        }
    }

    # The wire file opened for sending, at the receiver's <range/> offset
    # when it asked for one (a resumed transfer), the count of what was sent
    # starting there.
    method OpenWire {sid} {
        set Fd($sid) [open [dict get $Sessions $sid wirepath] rb]
        set off [dict get $Sessions $sid range_offset]
        if {$off > 0} { seek $Fd($sid) $off }
        dict set Sessions $sid sent $off
    }

    method OnChannelClosed {sid} {
        set s [dict get $Sessions $sid]
        if {[dict get $s state] in {complete done flushing verifying}} return
        if {[$self AllSent $sid]} {
            $self SentEverything $sid
            return
        }
        # A closed channel with bytes still to hand over is a failure.
        $self OnTransportFailed $sid "data channel closed"
    }

    # The send buffer drained below the mark: another window may go.
    method OnLow {sid} {
        if {[dict get $Sessions $sid direction] ne "send"} return
        dict set Sessions $sid window 0
        $self Pump $sid
    }

    # Hand the backend up to a window of chunks, then wait for dataLow.
    method Pump {sid} {
        if {![info exists Fd($sid)]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s state] ne "active"} return
        set pc [dict get $s pc]
        while {[dict get $Sessions $sid window] < $::tacky::media::DATA_WINDOW} {
            set chunk [read $Fd($sid) $::tacky::media::DATA_CHUNK]
            if {$chunk eq ""} {
                if {[eof $Fd($sid)]} {
                    $self SentEverything $sid
                    return
                }
                return
            }
            if {[catch {::tacky::media sendData $pc $chunk} err]} {
                $self Fail $sid "send: $err" connectivity-error 1
                return
            }
            if {![dict exists $Sessions $sid]} return
            set n [string length $chunk]
            dict set Sessions $sid sent [expr {[dict get $Sessions $sid sent] + $n}]
            dict set Sessions $sid window [expr {[dict get $Sessions $sid window] + $n}]
            $self Progress $sid
            # The last byte handed over: flushing from this moment, not from
            # the next dataLow. The receiver has every byte as soon as the
            # backend has drained, and closes its pc right after its receipt
            # -- which reached the sender as a closed channel while it still
            # thought itself `active`, and failed the transfer it had just
            # finished (JINGLE-FT.md §9, T's addendum).
            if {[dict get $Sessions $sid sent] >= [dict get $Sessions $sid wiresize]} {
                $self SentEverything $sid
                return
            }
        }
    }

    # Whether the sender has handed over every byte: a channel or pc that
    # goes away then is the receiver done, not a failure.
    method AllSent {sid} {
        set s [dict get $Sessions $sid]
        return [expr {[dict get $s direction] eq "send" && [dict get $s state] eq "active"
            && [dict get $s sent] >= [dict get $s wiresize] && [dict get $s wiresize] > 0}]
    }

    # The last byte went: the receiver's word (or a grace period) ends the
    # session. No <checksum/> follows (XEP-0234 §6.5 makes it optional):
    # the hash it would carry, of the wire bytes, is the one the offer
    # already named (DescriptionNode) or the request asked for
    # (HandleRequest), so the receiver has it in hand, verifies at its
    # last byte and may end the session before a checksum got there --
    # which would then draw an unknown-session error. A
    # file we could not hash has none to send either.
    method SentEverything {sid} {
        catch {close $Fd($sid)}
        unset -nocomplain Fd($sid)
        dict set Sessions $sid state flushing
        dict set Sessions $sid done_timer [tacky::clock after $DONE_GRACE_MS [mymethod OnDoneGrace $sid]]
        if {[dict get $Sessions $sid transport] eq "socks5"
                && [dict get $Sessions $sid s5b_chan] ne ""} {
            $self S5bHalfClose $sid [dict get $Sessions $sid s5b_chan]
        }
    }

    # The file is all written on the SOCKS5 stream: once the channel's
    # buffer is on the wire, our end of it is shut for writing, the end of
    # the bytestream a proxy relays on: Prosody's mod_proxy65 keeps the
    # last bytes it read in its relay until the sender's side closes.
    # The receiver reads the bytes ahead of the end, and an end after the
    # last byte is no failure on either side (S5bReadable); the session
    # still waits for the receiver's word.
    method S5bHalfClose {sid chan} {
        if {![dict exists $Sessions $sid] || [dict get $Sessions $sid s5b_chan] ne $chan
                || [dict get $Sessions $sid state] ne "flushing"} return
        if {[catch {chan pending output $chan} n]} return
        if {$n > 0} {
            fileevent $chan writable [mymethod S5bHalfClose $sid $chan]
            return
        }
        catch {fileevent $chan writable {}}
        if {[catch {close $chan write} err]} {
            jlog debug "jinglefile $sid: the SOCKS5 stream's write side not shut: $err"
        }
    }

    # No word from the receiver within the grace: the transfer fails
    # `unconfirmed`, with no fallback to HTTP. The receiver takes a file
    # only once it verifies and then says so (<received/>, a success
    # terminate), so silence is not a delivery. No upload follows, since
    # the peer may hold the file
    # after all; the user may send it again.
    method OnDoneGrace {sid} {
        if {![dict exists $Sessions $sid]} return
        if {[dict get $Sessions $sid state] ne "flushing"} return
        $self Fail $sid unconfirmed "" 0
    }

    # Bytes from the peer, over either transport.
    method OnBytes {sid bytes} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        # A byte past the last one announced, in the chunk that completes
        # the file or after it, is a sender that lied about the size.
        if {[dict get $s state] eq "verifying" && $bytes ne ""} {
            $self Fail $sid "more bytes than announced" failed-application 0
            return
        }
        if {![info exists Fd($sid)]} return
        if {[dict get $s state] ni {active connecting}} return
        set n [string length $bytes]
        set received [expr {[dict get $s received] + $n}]
        if {$received > [dict get $s wiresize]} {
            $self Fail $sid "more bytes than announced" failed-application 0
            return
        }
        if {[catch {puts -nonewline $Fd($sid) $bytes} err]} {
            $self Fail $sid "write: $err" failed-application 0
            return
        }
        dict set Sessions $sid received $received
        if {[dict get $s state] eq "connecting"} {
            dict set Sessions $sid state active
        }
        $self Progress $sid
        if {$received == [dict get $s wiresize]} {
            $self Complete $sid
        }
    }

    method Progress {sid} {
        if {[dict get $Sessions $sid state] eq "active"} { $self ArmStallTimer $sid }
        set s [dict get $Sessions $sid]
        set loaded [expr {[dict get $s direction] eq "send" ? [dict get $s sent] : [dict get $s received]}]
        if {$loaded > [dict get $s size]} { set loaded [dict get $s size] }
        $client file p2pProgress [dict get $s transfer_id] $loaded
    }

    # The receiver has every byte. The file is taken only once it verifies
    # (XEP-0234 §8): `verifying` until Verify says.
    method Complete {sid} {
        catch {close $Fd($sid)}
        unset -nocomplain Fd($sid)
        dict set Sessions $sid state verifying
        $self CancelConnectTimer $sid
        $self Verify $sid
    }

    # Judge the bytes in the .part against every hash the sender gave, in
    # the offer or a <checksum/> (hash_check: all that we can compute must
    # match). A match is taken (Received); a mismatch ends the session
    # media-error and nothing is filed. With no hash we can compute yet the
    # checksum is waited for, CHECKSUM_WAIT_MS; $final (the sender has
    # ended the session, or the wait ran out) decides on what is here.
    # A JET file needs no hash: its GCM tag, under a key only the sender
    # and we hold, is checked when it lands (p2p_land), which is stronger.
    # A plain file with no hash we can compute -- none at all, or only in
    # functions we lack, which vouch for nothing more -- is kept, marked
    # unverified (some clients send none).
    method Verify {sid {final 0}} {
        set s [dict get $Sessions $sid]
        set hashes [concat [dict get $s offered_hashes] [dict get $s remote_hashes]]
        if {[catch {hash_file_check $hashes [dict get $s part]} verdict]} {
            $self Fail $sid "cannot read the received bytes: $verdict" failed-application 0
            return
        }
        if {$verdict eq "unknown" && [dict get $s jet]} { set verdict ok }
        switch -- $verdict {
            ok {
                catch {tacky::clock after cancel [dict get $s verify_timer]}
                $self Received $sid
            }
            mismatch {
                $self Fail $sid "checksum mismatch" media-error 0
            }
            default {
                if {$final} {
                    $self Received $sid 0
                } elseif {[dict get $s verify_timer] eq ""} {
                    dict set Sessions $sid verify_timer \
                        [tacky::clock after $CHECKSUM_WAIT_MS [mymethod OnChecksumWait $sid]]
                }
            }
        }
    }

    method OnChecksumWait {sid} {
        if {![dict exists $Sessions $sid]} return
        dict set Sessions $sid verify_timer ""
        if {[dict get $Sessions $sid state] ne "verifying"} return
        $self Verify $sid 1
    }

    # The file verified ($verified 0: it came with no hash at all and is
    # kept unverified): it goes to rest first (a JET file's tag is checked
    # there), then the receipt and the terminate. A file that will not land
    # ends the session media-error instead, so the sender never hears
    # success for a file we threw away.
    method Received {sid {verified 1}} {
        set s [dict get $Sessions $sid]
        dict set Sessions $sid state complete
        set part [dict get $s part]
        if {[catch {
            set landed [$client file p2p_land -id [dict get $s transfer_id] -part $part \
                -name [dict get $s name] -key [dict get $s key] -iv [dict get $s iv] \
                -verified $verified]
        } err]} {
            jlog warn "direct transfer $sid: filing the received bytes failed: $err"
            if {![dict get $s peer_ended]} {
                $self SendTerminate $sid [dict get $s peer] media-error
            }
            $self EndRow $sid failed
            $client file p2pFail [dict get $s transfer_id] "at rest: $err"
            $self Teardown $sid
            return
        }
        if {![dict get $s peer_ended]} {
            set cname [dict get $s content_name]
            set creator [dict get $s content_creator]
            set jingle [j jingle -ns $NS_JINGLE -action session-info -sid $sid {
                j received -ns $NS_FT -creator $creator -name $cname
            }]
            $client iq request -type set -to [dict get $s peer] -payload $jingle
            $self SendTerminate $sid [dict get $s peer] success
        }
        # By the row's id (1.3.0 took -timestamp away); a row gone since
        # the offer has nothing to mark.
        set rowId [$client message messagestore idAt [dict get $s chat] [dict get $s row_ts]]
        if {$rowId ne ""} {
            $client message mark_p2p_received -chat [dict get $s chat] \
                -id $rowId -url [dict get $landed url] -verified $verified
        }
        $self StateDrop p2p_offer "[dict get $s chat]|[dict get $s row_ts]"
        if {[dict get $s resume_key] ne ""} { $self StateDrop p2p_partial [dict get $s resume_key] }
        $client file p2pDone [dict get $s transfer_id] [dict get $landed url]
        jlog inform "direct transfer $sid: received [dict get $s name] ([dict get $s size] bytes) from [dict get $s peer][expr {$verified ? "" : ", unverified: the sender gave no hash"}]"
        $self Teardown $sid
    }

    # The sender's end: the receiver said so, by its <received/> or its
    # success terminate ($peerEnded). The host hears `done` now either way;
    # after a <received/> the session waits in state `done` for the
    # receiver's terminate, which HandleSessionTerminate acks and tears
    # down (XEP-0166 §6.7: tearing it down here would have that terminate
    # refused unknown-session), and OnTerminateWait ends it with ours when
    # none comes.
    method Done {sid peerEnded} {
        set s [dict get $Sessions $sid]
        dict set Sessions $sid state done
        foreach t {done_timer timer} {
            catch {tacky::clock after cancel [dict get $s $t]}
        }
        set hash [$self WireHash $sid [dict get $s path]]
        set url [p2p_url $hash [dict get $s name]]
        $client file p2pDone [dict get $s transfer_id] $url
        jlog inform "direct transfer $sid: sent [dict get $s name] ([dict get $s size] bytes) to [dict get $s peer]"
        set cmd [dict get $s cmd]
        if {$peerEnded} {
            $self Teardown $sid
        } else {
            dict set Sessions $sid cmd ""
            dict set Sessions $sid term_timer [tacky::clock after $TERMINATE_WAIT_MS [mymethod OnTerminateWait $sid]]
        }
        if {$cmd ne ""} { {*}$cmd ok $url $sid [dict get $s peer] }
    }

    # The receiver confirmed the file and never ended the session: we do.
    method OnTerminateWait {sid} {
        if {![dict exists $Sessions $sid]} return
        dict set Sessions $sid term_timer ""
        if {[dict get $Sessions $sid state] ne "done"} return
        $self SendTerminate $sid [dict get $Sessions $sid peer] success
        $self Teardown $sid
    }

    # =========================================================================
    # IBB (stream O's module, through its API of JINGLE-FT.md §3.4)
    # =========================================================================

    method HaveIbb {} {
        return [expr {![catch {$client ibb info type}]}]
    }

    method IbbTransportNode {sid} {
        set s [dict get $Sessions $sid]
        return [j transport -ns $NS_IBB -block-size [dict get $s ibb_block] -sid [dict get $s ibb_sid]]
    }

    method IbbStartSending {sid} {
        set s [dict get $Sessions $sid]
        if {![$self HaveIbb]} {
            $self Fail $sid "no IBB in this build" failed-transport 1
            return
        }
        if {[catch {$self OpenWire $sid} err]} {
            $self Fail $sid "cannot read the file: $err" failed-application 1
            return
        }
        $client ibb open -to [dict get $s peer] -sid [dict get $s ibb_sid] \
            -block-size [dict get $s ibb_block] -command [mymethod OnIbbOpened $sid] \
            -events [mymethod OnIbbOutEvent $sid]
    }

    # The receiver closed the stream we send on: done when every byte went
    # (its word follows), a transport that died when not.
    method OnIbbOutEvent {sid event args} {
        if {![dict exists $Sessions $sid] || $event ne "close"} return
        if {[dict get $Sessions $sid state] ne "active"} return
        $self OnTransportFailed $sid "IBB closed by the peer"
    }

    # ibb's -command answers `ok` or `err REASON`.
    method OnIbbOpened {sid result {reason ""}} {
        if {![dict exists $Sessions $sid]} return
        if {$result ne "ok"} {
            $self Fail $sid "IBB open refused: $reason" failed-transport 1
            return
        }
        dict set Sessions $sid state active
        $self ArmStallTimer $sid
        $self IbbSendNext $sid
    }

    # One block in flight at a time: the IQ result is the ack.
    method IbbSendNext {sid} {
        if {![info exists Fd($sid)] || ![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s state] ne "active"} return
        set chunk [read $Fd($sid) [dict get $s ibb_block]]
        if {$chunk eq "" && [eof $Fd($sid)]} {
            # Flushing (the grace armed) before the close goes.
            $self SentEverything $sid
            catch {$client ibb close -sid [dict get $s ibb_sid]}
            return
        }
        if {[catch {$client ibb send -sid [dict get $s ibb_sid] -bytes $chunk \
                -command [mymethod OnIbbSent $sid [string length $chunk]]} err]} {
            $self OnTransportFailed $sid "IBB: $err"
        }
    }

    method OnIbbSent {sid n result {reason ""}} {
        if {![dict exists $Sessions $sid]} return
        if {$result ne "ok"} {
            $self Fail $sid "IBB block refused: $reason" connectivity-error 1
            return
        }
        dict set Sessions $sid sent [expr {[dict get $Sessions $sid sent] + $n}]
        $self Progress $sid
        $self IbbSendNext $sid
    }

    method IbbStartReceiving {sid} {
        set s [dict get $Sessions $sid]
        if {![$self HaveIbb]} {
            $self Fail $sid "no IBB in this build" unsupported-transports 0
            return
        }
        # Only the session's peer may open the stream, and a sid another
        # session's stream already holds is refused rather than taken over.
        if {[catch {$client ibb handler -sid [dict get $s ibb_sid] \
                -peer [dict get $s peer] -command [mymethod OnIbbEvent $sid]} err]} {
            # Not ours to forget on the way out: it is the other session's.
            dict set Sessions $sid ibb_sid ""
            $self Fail $sid $err failed-transport 0
        }
    }

    method OnIbbEvent {sid event args} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        switch -- $event {
            open  {
                $client ibb accept -sid [dict get $s ibb_sid]
                dict set Sessions $sid state active
                $self ArmStallTimer $sid
            }
            data  { $self OnBytes $sid [dict get $args -bytes] }
            close {
                if {[dict get $s state] ni {complete done verifying}} {
                    $self OnTransportFailed $sid "IBB closed early"
                }
            }
            error { $self OnTransportFailed $sid "IBB: [dict getdef $args -reason error]" }
        }
    }

    # =========================================================================
    # SOCKS5 Bytestreams (XEP-0260 over XEP-0065; the mechanics in s5b.tcl)
    # =========================================================================
    #
    # The transport `socks5`, between the data channel and IBB in the
    # default order. Each side offers candidates in its transport (the
    # initiator in the initiate or its transport-replace, the responder in
    # its session-accept or transport-accept):
    #
    #   direct  this device's address on the route to its server (s5b.tcl
    #           local_addresses) with a listener of ours on it, while the
    #           session wants it; only when the account goes direct and
    #           `file_transfer_p2p` is not "0"; priority 126<<16 + pref
    #   proxy   the server's XEP-0065 proxy (`set_proxy`'s, else the first
    #           `proxies` finds), its streamhost; priority 10<<16 + pref
    #
    # and tries the other's in priority order, at most S5B_MAX_CANDIDATES,
    # one at a time: a TCP connect and a SOCKS5 CONNECT for the DST.ADDR of
    # XEP-0260 §2.2, SHA1(SID + offerer + other) -- the transport's sid, the
    # full JIDs. The first that answers success is reported in a
    # transport-info <candidate-used cid/>, none <candidate-error/>. With
    # both reports in, the higher priority wins, a tie going to the one the
    # initiator used (§2.4); a proxy candidate is then activated by the side
    # that offered it (it connects to its own proxy as well and sends the
    # XEP-0065 <activate/> naming the other side, then <activated cid/>, or
    # <proxy-error/>), and the bytes cross: the side that holds the file
    # writes them, the other reads, and the session ends as over any
    # transport (checksum, received, terminate). Both reports errors, a
    # proxy error, or a stream that breaks: the initiator replaces the
    # transport with IBB when the peer speaks it and the file is small
    # enough, else the transfer fails and the sender uploads.
    #
    # Through a proxy (the account's proxy, Tor or I2P) nothing is direct:
    # no listener and no direct candidate of ours, and of the peer's only
    # the proxy candidates are tried, every connection -- to theirs and to
    # ours -- made through the account's proxy, so the peer and its server
    # learn no address of ours. A peer's candidate naming an unusable
    # address (unspecified, multicast, broadcast) is never tried, nor one
    # on the loopback unless our own route to the server is (a peer or a
    # proxy on the same host, the rigs; never through a proxy): a loopback
    # candidate would otherwise have us probe our own ports for whoever
    # offers it. The loopback is judged on the text first (every spelling
    # of an address literal, s5b_ip_is_loopback) and, on a direct route, on
    # the addresses the host resolves to (`$s5b dial -remote`), so neither
    # `2130706433` nor a name for 127.0.0.1 gets through. Through a proxy
    # the proxy resolves the host: a name it takes to its own loopback
    # reaches the proxy's host, which is that host's business.
    #
    # Under ice_relay_only (since 1.2.13) nothing names or reaches this
    # device either: no listener and no direct candidate of ours, and of
    # the peer's only a proxy candidate of our own server's (file.tcl
    # OwnService) is dialled -- never the peer's address, nor the peer's
    # server's proxy, which would learn ours. Our proxy candidate is
    # offered as ever, so a peer that dials it carries the file. With
    # `file_transfer_p2p` "0" the address is still learnt (for that rule)
    # but no listener is opened and no direct candidate offered. "0"
    # does not keep a file from going direct at all: it and
    # unset both send direct only where the server takes no upload of the
    # file (message.tcl DirectTarget), and then without our listener --
    # the data channel and the peer's or the server's proxy candidates.

    # A peer's <transport/> of XEP-0260 that we can take: a sid, TCP.
    method S5bUsable {node} {
        if {$node eq "" || ![$self HaveS5b]} { return 0 }
        if {[xsearch $node -get @sid] eq ""} { return 0 }
        set mode [xsearch $node -get @mode]
        return [expr {$mode in {"" tcp}}]
    }

    # The candidates of a peer's <transport/>, checked (a priority is
    # XEP-0260's 32-bit one), best first.
    method S5bParseCandidates {node} {
        set out {}
        set seen {}
        foreach c [xsearch $node candidate] {
            lassign [xsearch $c -get {@cid @host @jid @port @priority @type}] cid host cj port prio type
            if {$type eq ""} { set type direct }
            if {$cid eq "" || $cid in $seen || $host eq "" || [s5b_ip_is_unusable $host]
                    || ![::tacky::xmpp::isint $port] || $port < 1 || $port > 65535
                    || ![::tacky::xmpp::isint $prio] || $prio < 0 || $prio > 0xFFFFFFFF
                    || ![dict exists $S5B_TYPE_PREF $type] || ![jid valid $cj]} continue
            lappend seen $cid
            lappend out [dict create cid $cid host $host jid $cj port [scan $port %d] \
                priority $prio type $type]
        }
        return [lrange [lsort -command s5b_by_priority $out] 0 [expr {$S5B_MAX_CANDIDATES - 1}]]
    }

    method S5bTakeCandidates {sid jingle} {
        set node [xsearch $jingle content transport -ns $NS_S5B -get node]
        if {$node eq ""} return
        dict set Sessions $sid s5b_remote [$self S5bParseCandidates $node]
    }

    # The account's route: "" direct, else the proxy dict its connections take.
    method Route {} {
        if {[catch {$client cget -proxy} route]} { return "" }
        return $route
    }

    # Gather our candidates, then $action with our <transport/>: initiate,
    # accept (and try the peer's), replace, or transport-accept (and try
    # the peer's).
    method S5bOffer {sid action} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s s5b_sid] eq ""} { dict set Sessions $sid s5b_sid [$self NewSid] }
        set ssid [dict get $Sessions $sid s5b_sid]
        set me [$client cget -jid]
        set peer [dict get $s peer]
        set route [$self Route]
        set gen [$self S5bNewGen $sid]
        dict set Sessions $sid s5b_route $route
        dict set Sessions $sid s5b_relay [$client extdisco relayOnly]
        dict set Sessions $sid s5b_local {}
        dict set Sessions $sid s5b_dst_ours [::tacky_s5b::dstaddr $ssid $me $peer]
        dict set Sessions $sid s5b_dst_theirs [::tacky_s5b::dstaddr $ssid $peer $me]
        dict set Sessions $sid s5b_gather [dict create addrs 0 proxies 0 action $action \
            timer [tacky::clock after $S5B_GATHER_MS [mymethod S5bGathered $sid $gen 1]]]
        if {$route eq ""} {
            $s5b local_addresses [mymethod S5bOnAddrs $sid $gen]
        } else {
            $self S5bOnAddrs $sid $gen {}
        }
        $s5b proxies [mymethod S5bOnProxies $sid $gen]
    }

    # A new generation of the session's SOCKS5 state: the answers to an
    # older one (a gather, a dial, a listener of a transport replaced since)
    # are dropped.
    method S5bNewGen {sid} {
        set gen [incr S5bGenCounter]
        dict set Sessions $sid s5b_gen $gen
        return $gen
    }
    variable S5bGenCounter 0

    method S5bCurrent {sid gen} {
        return [expr {[dict exists $Sessions $sid] && [dict get $Sessions $sid s5b_gen] == $gen}]
    }

    method S5bOnAddrs {sid gen addrs} {
        if {![$self S5bCurrent $sid $gen]} return
        # Our route to the server on the loopback: a peer's loopback
        # candidate may then be one beside us (S5bDialAll).
        set lo 0
        foreach a $addrs { if {[s5b_ip_is_loopback $a]} { set lo 1 } }
        dict set Sessions $sid s5b_loopback $lo
        set direct {}
        if {[llength $addrs] && [tacky_setting_get $client file_transfer_p2p 1] ne "0"
                && ![dict getdef $Sessions $sid s5b_relay 0]} {
            set port [$s5b listen $addrs [dict get $Sessions $sid s5b_dst_ours] \
                [mymethod S5bInbound $sid $gen]]
            if {$port > 0} {
                set me [$client cget -jid]
                set i 0
                foreach a $addrs {
                    lappend direct [dict create cid [$self S5bCid] host $a jid $me port $port \
                        type direct priority [expr {(126 << 16) + 65535 - $i}]]
                    incr i
                }
            }
        }
        dict set Sessions $sid s5b_local [list {*}$direct {*}[dict get $Sessions $sid s5b_local]]
        dict set Sessions $sid s5b_gather addrs 1
        $self S5bGathered $sid $gen 0
    }

    method S5bOnProxies {sid gen proxies} {
        if {![$self S5bCurrent $sid $gen]} return
        set pick [$self PickProxy $proxies]
        if {$pick ne ""} {
            set local [dict get $Sessions $sid s5b_local]
            lappend local [dict create cid [$self S5bCid] \
                host [dict get $pick host] jid [dict get $pick jid] port [dict get $pick port] \
                type proxy priority [expr {(10 << 16) + 65535}]]
            dict set Sessions $sid s5b_local $local
        }
        dict set Sessions $sid s5b_gather proxies 1
        $self S5bGathered $sid $gen 0
    }

    # The proxy our candidates name: `set_proxy`'s when the server lists
    # it, else the first; "" for none.
    method PickProxy {proxies} {
        set want [$self StateGet jinglefile_prefs proxy]
        foreach p $proxies {
            if {$want ne "" && ([string equal -nocase [dict get $p jid] $want]
                    || [string equal -nocase [jid bare [dict get $p jid]] $want])} { return $p }
        }
        return [lindex $proxies 0]
    }

    method S5bGathered {sid gen force} {
        if {![$self S5bCurrent $sid $gen]} return
        set g [dict get $Sessions $sid s5b_gather]
        if {$g eq ""} return
        if {!$force && !([dict get $g addrs] && [dict get $g proxies])} return
        catch {tacky::clock after cancel [dict get $g timer]}
        dict set Sessions $sid s5b_gather ""
        set s [dict get $Sessions $sid]
        set node [$self S5bTransportNode $sid]
        jlog debug "direct transfer $sid: SOCKS5 candidates [lmap c [dict get $s s5b_local] {
            format %s:%s/%s [dict get $c host] [dict get $c port] [dict get $c type]}]"
        switch -- [dict get $g action] {
            initiate { $self ShipInitiate $sid $node }
            accept {
                $self ShipAccept $sid $node
                $self S5bDialAll $sid
            }
            replace {
                set jingle [j jingle -ns $NS_JINGLE -action transport-replace -sid $sid \
                        -initiator [$client cget -jid] {
                    j content -creator initiator -name [dict get $s content_name] {
                        j #as-is $node
                    }
                }]
                $client iq request -type set -to [dict get $s peer] -payload $jingle \
                    -command [mymethod OnOwnReplaceAnswer $sid socks5]
            }
            transport-accept {
                $self SendTransportVerdict $sid transport-accept $node
                $self S5bDialAll $sid
            }
        }
    }

    # Our <transport/>: the sid, our DST.ADDR, the mode (the initiator's
    # to give, XEP-0260 §2.2), our candidates.
    method S5bTransportNode {sid} {
        set s [dict get $Sessions $sid]
        set attrs [list -sid [dict get $s s5b_sid] -dstaddr [dict get $s s5b_dst_ours]]
        if {[dict get $s initiator]} { lappend attrs -mode tcp }
        set cands [dict get $s s5b_local]
        return [j transport -ns $NS_S5B {*}$attrs {
            foreach c $cands {
                j candidate -ns $NS_S5B -cid [dict get $c cid] -host [dict get $c host] \
                    -jid [dict get $c jid] -port [dict get $c port] \
                    -priority [dict get $c priority] -type [dict get $c type]
            }
        }]
    }

    method S5bCid {} {
        binary scan [tacky::omemo::random 6] H* hex
        return $hex
    }

    # Try the peer's candidates, best first, one at a time.
    method S5bDialAll {sid} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        set route [dict get $s s5b_route]
        set ownLoopback [dict get $s s5b_loopback]
        set queue {}
        set relay [dict getdef $s s5b_relay 0]
        foreach c [dict get $s s5b_remote] {
            if {$route ne "" && [dict get $c type] ne "proxy"} continue
            # ice_relay_only: our own server's proxy alone, never the
            # peer's address nor another server's proxy.
            if {$relay && ([dict get $c type] ne "proxy" || ![$client file OwnService [dict get $c jid]])} continue
            if {[s5b_ip_is_loopback [dict get $c host]] && !$ownLoopback} continue
            lappend queue $c
        }
        dict set Sessions $sid s5b_queue $queue
        $self S5bDialNext $sid [dict get $s s5b_gen]
    }

    method S5bDialNext {sid gen} {
        if {![$self S5bCurrent $sid $gen]} return
        set queue [dict get $Sessions $sid s5b_queue]
        if {[llength $queue] == 0} {
            dict set Sessions $sid s5b_dial ""
            dict set Sessions $sid s5b_used error
            $self S5bInfo $sid [j candidate-error -ns $NS_S5B]
            $self S5bDecide $sid
            return
        }
        set c [lindex $queue 0]
        dict set Sessions $sid s5b_queue [lrange $queue 1 end]
        set route [dict get $Sessions $sid s5b_route]
        dict set Sessions $sid s5b_dial [$s5b dial [dict get $c host] [dict get $c port] \
            [dict get $Sessions $sid s5b_dst_theirs] [mymethod S5bOnDial $sid $gen [dict get $c cid]] \
            -proxy $route -remote [expr {![dict get $Sessions $sid s5b_loopback]}]]
    }

    method S5bOnDial {sid gen cid result {chan ""}} {
        if {![$self S5bCurrent $sid $gen]} {
            if {$result eq "ok"} { catch {close $chan} }
            return
        }
        dict set Sessions $sid s5b_dial ""
        if {$result ne "ok"} {
            jlog debug "direct transfer $sid: SOCKS5 candidate $cid: $chan"
            $self S5bDialNext $sid $gen
            return
        }
        dict set Sessions $sid s5b_dialed $chan
        dict set Sessions $sid s5b_used $cid
        $self S5bInfo $sid [j candidate-used -ns $NS_S5B -cid $cid]
        $self S5bDecide $sid
    }

    # The peer connected to our listener with this session's DST.ADDR.
    method S5bInbound {sid gen chan} {
        if {![$self S5bCurrent $sid $gen] || [dict get $Sessions $sid s5b_inbound] ne ""} {
            catch {close $chan}
            return
        }
        dict set Sessions $sid s5b_inbound $chan
    }

    # A transport-info of the SOCKS5 transport: the peer's report, its
    # activation, its proxy's failure.
    method HandleS5bInfo {sid jingle} {
        set s [dict get $Sessions $sid]
        set node [xsearch $jingle content transport -ns $NS_S5B -get node]
        if {$node eq "" || [xsearch $node -get @sid] ne [dict get $s s5b_sid]} return
        set used [xsearch $node candidate-used -get @cid]
        if {[llength [xsearch $node candidate-used]] > 0} {
            if {[dict get $s s5b_peer_used] ne ""} return
            # Only a candidate we offered counts; anything else is no use.
            set known 0
            foreach c [dict get $s s5b_local] { if {[dict get $c cid] eq $used} { set known 1 } }
            # Not [expr {$known ? $used : ...}]: expr hands back a cid that
            # reads as a number in its canonical form (6055e0473195 as Inf,
            # 012345678901 as 12345678901), which then names no candidate.
            if {!$known} { set used error }
            dict set Sessions $sid s5b_peer_used $used
            $self S5bDecide $sid
        } elseif {[llength [xsearch $node candidate-error]] > 0} {
            if {[dict get $s s5b_peer_used] ne ""} return
            dict set Sessions $sid s5b_peer_used error
            $self S5bDecide $sid
        } elseif {[llength [xsearch $node activated]] > 0} {
            if {[dict get $s s5b_wait] ne "" && [xsearch $node activated -get @cid] eq [dict get $s s5b_wait]} {
                dict set Sessions $sid s5b_wait ""
                $self S5bReady $sid [dict get $s s5b_dialed]
            }
        } elseif {[llength [xsearch $node proxy-error]] > 0} {
            if {[dict get $s s5b_wait] ne ""} {
                $self S5bFailed $sid "the peer's proxy failed"
            }
        }
    }

    # Both reports in: the candidate nominated (XEP-0260 §2.4), and the
    # stream it gives.
    method S5bDecide {sid} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        set ours [dict get $s s5b_used]
        set theirs [dict get $s s5b_peer_used]
        if {$ours eq "" || $theirs eq "" || [dict get $s s5b_decided]} return
        dict set Sessions $sid s5b_decided 1
        if {$ours eq "error" && $theirs eq "error"} {
            $self S5bFailed $sid "no SOCKS5 candidate connected either way"
            return
        }
        set remote [s5b_find [dict get $s s5b_remote] $ours]
        set local [s5b_find [dict get $s s5b_local] $theirs]
        if {$remote eq ""} {
            set pick local
        } elseif {$local eq ""} {
            set pick remote
        } elseif {[dict get $remote priority] != [dict get $local priority]} {
            set pick [expr {[dict get $remote priority] > [dict get $local priority] ? "remote" : "local"}]
        } else {
            # A tie: the candidate the initiator used.
            set pick [expr {[dict get $s initiator] ? "remote" : "local"}]
        }
        if {$pick eq "remote"} {
            # The peer's candidate, which we dialled: ours to keep; a proxy
            # of theirs waits for their <activated/>.
            catch {close [dict get $s s5b_inbound]}
            dict set Sessions $sid s5b_inbound ""
            jlog debug "direct transfer $sid: SOCKS5 over the peer's [dict get $remote type] candidate [dict get $remote cid]"
            if {[dict get $remote type] eq "proxy"} {
                dict set Sessions $sid s5b_wait [dict get $remote cid]
                return
            }
            $self S5bReady $sid [dict get $s s5b_dialed]
            return
        }
        catch {close [dict get $s s5b_dialed]}
        dict set Sessions $sid s5b_dialed ""
        jlog debug "direct transfer $sid: SOCKS5 over our [dict get $local type] candidate [dict get $local cid]"
        if {[dict get $local type] eq "proxy"} {
            $self S5bActivate $sid $local
            return
        }
        set chan [dict get $s s5b_inbound]
        dict set Sessions $sid s5b_inbound ""
        if {$chan eq ""} {
            $self S5bFailed $sid "the peer used our candidate, but nothing connected to it"
            return
        }
        $self S5bReady $sid $chan
    }

    # Our proxy was nominated: we connect to it too, as the requester, and
    # activate the stream for the peer (XEP-0065 §6.3).
    method S5bActivate {sid cand} {
        set s [dict get $Sessions $sid]
        set gen [dict get $s s5b_gen]
        dict set Sessions $sid s5b_dial [$s5b dial [dict get $cand host] [dict get $cand port] \
            [dict get $s s5b_dst_ours] [mymethod S5bOnOwnProxy $sid $gen $cand] \
            -proxy [dict get $s s5b_route]]
    }

    method S5bOnOwnProxy {sid gen cand result {chan ""}} {
        if {![$self S5bCurrent $sid $gen]} {
            if {$result eq "ok"} { catch {close $chan} }
            return
        }
        dict set Sessions $sid s5b_dial ""
        if {$result ne "ok"} {
            $self S5bInfo $sid [j proxy-error -ns $NS_S5B]
            $self S5bFailed $sid "our proxy: $chan"
            return
        }
        dict set Sessions $sid s5b_dialed $chan
        $s5b activate [dict get $cand jid] [dict get $Sessions $sid s5b_sid] \
            [dict get $Sessions $sid peer] [mymethod S5bOnActivated $sid $gen [dict get $cand cid]]
    }

    method S5bOnActivated {sid gen cid result {why ""}} {
        if {![$self S5bCurrent $sid $gen]} return
        if {$result ne "ok"} {
            $self S5bInfo $sid [j proxy-error -ns $NS_S5B]
            $self S5bFailed $sid $why
            return
        }
        $self S5bInfo $sid [j activated -ns $NS_S5B -cid $cid]
        $self S5bReady $sid [dict get $Sessions $sid s5b_dialed]
    }

    # A transport-info of ours carrying $child.
    method S5bInfo {sid child} {
        set s [dict get $Sessions $sid]
        set jingle [j jingle -ns $NS_JINGLE -action transport-info -sid $sid {
            j content -creator initiator -name [dict get $s content_name] {
                j transport -ns $NS_S5B -sid [dict get $s s5b_sid] {
                    j #as-is $child
                }
            }
        }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle
    }

    # The SOCKS5 transport did not come up. The initiator moves on (IBB,
    # or the sender's upload); the responder waits for its word (a
    # transport-replace or a terminate), which the connect timer bounds.
    method S5bFailed {sid why} {
        if {![dict exists $Sessions $sid]} return
        if {[dict get $Sessions $sid initiator]} {
            $self OnTransportFailed $sid "SOCKS5: $why"
            return
        }
        jlog inform "direct transfer $sid: SOCKS5: $why; waiting for the initiator"
    }

    # The nominated stream: the side holding the file writes it, the
    # other reads.
    method S5bReady {sid chan} {
        if {![dict exists $Sessions $sid]} return
        if {$chan eq ""} {
            $self S5bFailed $sid "no stream"
            return
        }
        dict set Sessions $sid s5b_chan $chan
        dict set Sessions $sid s5b_dialed ""
        fconfigure $chan -blocking 0 -translation binary -buffering full -buffersize $S5B_WRITE
        dict set Sessions $sid state active
        $self ArmStallTimer $sid
        fileevent $chan readable [mymethod S5bReadable $sid $chan]
        if {[dict get $Sessions $sid direction] eq "send"} {
            if {[catch {$self OpenWire $sid} err]} {
                $self Fail $sid "cannot read the file: $err" failed-application 1
                return
            }
            fileevent $chan writable [mymethod S5bPump $sid $chan]
        }
    }

    # One chunk per writable event, with no more than S5B_BUFFERED waiting
    # in the channel's own buffer, which hands the socket S5B_WRITE bytes a
    # write: Prosody's mod_proxy65 reads a relayed stream 4096 bytes at
    # a time. What ends a stall is the
    # end of the stream after the last byte (S5bHalfClose); the smaller
    # writes are the relay's own size.
    typevariable S5B_CHUNK 65536
    typevariable S5B_WRITE 4096
    typevariable S5B_BUFFERED 262144
    method S5bPump {sid chan} {
        if {![dict exists $Sessions $sid] || ![info exists Fd($sid)]
                || [dict get $Sessions $sid state] ne "active"} {
            catch {fileevent $chan writable {}}
            return
        }
        if {[chan pending output $chan] > $S5B_BUFFERED} return
        set chunk [read $Fd($sid) $S5B_CHUNK]
        if {$chunk eq ""} {
            if {[eof $Fd($sid)]} {
                fileevent $chan writable {}
                $self SentEverything $sid
            }
            return
        }
        if {[catch {puts -nonewline $chan $chunk; flush $chan} err]} {
            fileevent $chan writable {}
            $self OnTransportFailed $sid "SOCKS5: $err"
            return
        }
        dict set Sessions $sid sent [expr {[dict get $Sessions $sid sent] + [string length $chunk]}]
        $self Progress $sid
        if {[dict get $Sessions $sid sent] >= [dict get $Sessions $sid wiresize]} {
            fileevent $chan writable {}
            $self SentEverything $sid
        }
    }

    method S5bReadable {sid chan} {
        if {![dict exists $Sessions $sid] || [dict get $Sessions $sid s5b_chan] ne $chan} {
            catch {fileevent $chan readable {}}
            return
        }
        if {[catch {read $chan} data]} {
            fileevent $chan readable {}
            $self OnTransportFailed $sid "SOCKS5: $data"
            return
        }
        if {$data ne "" && [dict get $Sessions $sid direction] eq "recv"} {
            $self OnBytes $sid $data
            if {![dict exists $Sessions $sid]} return
        }
        if {[eof $chan]} {
            fileevent $chan readable {}
            set state [dict get $Sessions $sid state]
            if {$state in {active connecting}} {
                $self OnTransportFailed $sid "the SOCKS5 stream closed early"
            }
        }
    }

    # Every socket of the session's SOCKS5 transport, closed; whatever is
    # still on its way for it, dropped.
    method S5bClose {sid} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s s5b_gen] == 0 && [dict get $s s5b_chan] eq ""} return
        set g [dict get $s s5b_gather]
        if {$g ne ""} { catch {tacky::clock after cancel [dict get $g timer]} }
        if {$s5b ne ""} {
            if {[dict get $s s5b_dial] ne ""} { $s5b cancel [dict get $s s5b_dial] }
            if {[dict get $s s5b_dst_ours] ne ""} { $s5b unlisten [dict get $s s5b_dst_ours] }
        }
        foreach k {s5b_dialed s5b_inbound s5b_chan} {
            if {[dict get $s $k] ne ""} { catch {close [dict get $s $k]} }
        }
        foreach {k v} {s5b_gen 0 s5b_gather "" s5b_dial "" s5b_dialed "" s5b_inbound ""
                s5b_chan "" s5b_used "" s5b_peer_used "" s5b_decided 0 s5b_wait ""
                s5b_queue {} s5b_local {} s5b_dst_ours "" s5b_dst_theirs ""} {
            dict set Sessions $sid $k $v
        }
    }

    # The transport after the session's own in its order that both ends
    # can use, "" for none: what a failed one is replaced by.
    method NextTransport {sid} {
        set s [dict get $Sessions $sid]
        set list [dict get $s transports]
        set i [lsearch -exact $list [dict get $s transport]]
        foreach t [lrange $list [expr {$i + 1}] end] {
            switch -- $t {
                socks5 { if {[$self HaveS5b]} { return socks5 } }
                ibb    { if {[$self HaveIbb]} { return ibb } }
            }
        }
        return ""
    }

    # =========================================================================
    # The account's proxies and transport order (the wire's)
    # =========================================================================

    # proxies -acc A -command CB ?-onerror E? ?-refresh 1?: the server's
    # XEP-0065 proxies, {{jid J host H port N} ...}; {} in a build without
    # sockets or when the server lists none.
    method proxies {args} {
        array set opts {-command "" -onerror "" -refresh 0}
        array set opts $args
        if {$opts(-command) eq ""} { error "jinglefile proxies: -command required" }
        if {$s5b eq ""} {
            {*}$opts(-command) {}
            return
        }
        $s5b proxies $opts(-command) [string is true -strict $opts(-refresh)]
    }

    # proxy -acc A -command CB: the proxy our candidates name, '' for none.
    method proxy {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        if {$opts(-command) eq ""} { error "jinglefile proxy: -command required" }
        if {$s5b eq ""} {
            {*}$opts(-command) ""
            return
        }
        $s5b proxies [list apply {{self cmd proxies} {
            set p [$self PickProxy $proxies]
            {*}$cmd [if {$p ne ""} {dict get $p jid}]
        }} $self $opts(-command)]
    }

    tackymethod set_proxy {args} {
        set want [string trim [dict getdef $args -jid ""]]
        if {$want eq ""} {
            $self StateDrop jinglefile_prefs proxy
            return ""
        }
        if {![jid valid $want]} { error "set_proxy: not a JID: $want" }
        $self StatePut jinglefile_prefs proxy $want
        return ""
    }

    tackymethod set_transports {args} {
        set list [dict getdef $args -transports {}]
        set seen {}
        foreach t $list {
            if {$t ni {datachannel socks5 ibb}} {
                error "set_transports: $t is not a transport of this build (datachannel, socks5, ibb)"
            }
            if {$t in $seen} { error "set_transports: $t named twice" }
            lappend seen $t
        }
        if {[llength $list] == 0} {
            $self StateDrop jinglefile_prefs transports
        } else {
            $self StatePut jinglefile_prefs transports $list
        }
        return ""
    }

    tackymethod transports {args} {
        return [$self TransportOrder]
    }

    method TransportOrder {} {
        set v [$self StateGet jinglefile_prefs transports]
        if {$v eq "" || [catch {llength $v}]} { return $TRANSPORT_ORDER }
        return $v
    }

    # =========================================================================
    # Failure, the fallback and the end
    # =========================================================================

    # The transport died. As the initiator with IBB still to try and a file
    # small enough, transport-replace; else the session fails, and the
    # caller falls back to HTTP.
    method OnTransportFailed {sid why} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s state] in {complete done verifying}} return
        # The next transport of the session's order: SOCKS5 after the data
        # channel, IBB after either. A failed data channel is never
        # replaced by another one: a transport-replace naming the transport
        # the session already has crashes Conversations 2.21.2 and Monocles
        # 2.3.1 (IllegalStateException in WebRTCDataChannelTransport),
        # which then answer nothing, and with UDP blocked a second pc fails
        # as the first did. Up to 1.3.3 one such retry went first, and its
        # unanswered minute ended in the upload, SOCKS5 and IBB never tried
        # (interop#88 bug 14).
        set next [$self NextTransport $sid]
        if {[dict get $s initiator] && [dict get $s senders] eq "initiator"
                && [dict get $s transport] in {datachannel socks5}
                && $next eq "socks5" && [dict get $s state] ni {replacing}} {
            jlog inform "direct transfer $sid: $why; trying SOCKS5"
            $self DropPc $sid
            catch {close $Fd($sid)}
            unset -nocomplain Fd($sid)
            dict set Sessions $sid sent 0
            dict set Sessions $sid transport socks5
            dict set Sessions $sid s5b_sid ""
            dict set Sessions $sid s5b_remote {}
            dict set Sessions $sid state replacing
            $self ArmConnectTimer $sid
            $client file p2pTransport [dict get $s transfer_id] socks5
            $self S5bOffer $sid replace
            return
        }
        if {[dict get $s initiator] && [dict get $s senders] eq "initiator"
                && [dict get $s transport] in {datachannel socks5}
                && $next eq "ibb" && [dict get $s state] ni {replacing}} {
            jlog inform "direct transfer $sid: $why; trying IBB"
            $self DropPc $sid
            catch {close $Fd($sid)}
            unset -nocomplain Fd($sid)
            dict set Sessions $sid sent 0
            dict set Sessions $sid transport ibb
            dict set Sessions $sid ibb_sid [$self NewSid]
            dict set Sessions $sid state replacing
            $self ArmConnectTimer $sid
            $client file p2pTransport [dict get $s transfer_id] ibb
            set jingle [j jingle -ns $NS_JINGLE -action transport-replace -sid $sid \
                    -initiator [$client cget -jid] {
                j content -creator initiator -name [dict get $s content_name] {
                    j #as-is [$self IbbTransportNode $sid]
                }
            }]
            $client iq request -type set -to [dict get $s peer] -payload $jingle \
                -command [mymethod OnOwnReplaceAnswer $sid ibb]
            return
        }
        $self Fail $sid $why connectivity-error [expr {[dict get $s direction] eq "send"}]
    }

    # The iq answer to a transport-replace of ours (the initiator's, to
    # $transport). An error is the peer refusing it as a transport-reject
    # would (ReplaceRefused); a result says nothing yet, the
    # transport-accept or transport-reject is what decides.
    method OnOwnReplaceAnswer {sid transport stanza} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[xsearch $stanza -get @type] ne "error" || ![dict get $s initiator]
                || [dict get $s state] ne "replacing" || [dict get $s transport] ne $transport} return
        set cond [dict get [::tacky::xmpp::stanza_error $stanza] condition]
        $self ReplaceRefused $sid "the peer refused [$self TransportName $transport] ($cond)"
    }

    # Our transport-replace refused, by a transport-reject or an error:
    # the next transport of the session's order, as when the transport
    # itself failed; none left, the session fails and the sender uploads.
    # A peer that offers s5b and ibb and takes no SOCKS5 still gets IBB.
    method ReplaceRefused {sid why} {
        if {[$self NextTransport $sid] eq ""} {
            $self Fail $sid $why failed-transport 1
            return
        }
        # The replace is answered: no longer `replacing`, so
        # OnTransportFailed may replace again.
        dict set Sessions $sid state connecting
        $self OnTransportFailed $sid $why
    }

    # The session is over without the file. $jingleReason names what we
    # tell the peer ("" for nothing: the peer ended it); $fallback is what
    # the sender's caller is told about HTTP.
    method Fail {sid why {jingleReason ""} {fallback 0}} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        jlog inform "direct transfer $sid failed: $why"
        if {$jingleReason ne "" && ![dict get $s peer_ended]} {
            $self SendTerminate $sid [dict get $s peer] $jingleReason
        }
        set reason $why
        if {[dict get $s peer_ended]} { set reason $why }
        if {[dict get $s direction] eq "recv"} {
            $self EndRow $sid [expr {$why in {cancelled declined expired} ? $why : "failed"}]
            $self MaybeKeepPartial $sid $why
        }
        $client file p2pFail [dict get $s transfer_id] $reason
        set cmd [dict get $s cmd]
        $self Teardown $sid
        if {$cmd ne ""} { {*}$cmd failed $reason $fallback }
    }

    # cancel -sid SID: the user stopped it (the file module's `cancel`
    # reaches here through the transfer's cancel hook).
    method cancel {args} {
        array set opts {-sid ""}
        array set opts $args
        set sid $opts(-sid)
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s state] in {complete done}} return
        if {[dict get $s state] eq "offered"} {
            $self decline -sid $sid
            return
        }
        jlog inform "direct transfer $sid cancelled"
        # One still waiting for keys was never offered.
        if {[dict get $s state] ne "keys"} { $self SendTerminate $sid [dict get $s peer] cancel }
        if {[dict get $s direction] eq "recv"} { $self EndRow $sid cancelled }
        set cmd [dict get $s cmd]
        $self Teardown $sid
        if {$cmd ne ""} { {*}$cmd cancelled }
    }

    # An incoming row that will never get its file says so.
    method EndRow {sid state} {
        set s [dict get $Sessions $sid]
        if {[dict get $s row_ts] eq ""} return
        catch {
            $client message mark_p2p_state -chat [dict get $s chat] \
                -id [$client message messagestore idAt [dict get $s chat] [dict get $s row_ts]] -state $state
        }
    }

    # A fresh stream invalidates every sid: nothing routes back to a
    # session that died with the old stream. The sender's rows fail (a
    # retry is an upload); the receiver's say so. A send still waiting for
    # keys was never offered, so its file goes by upload.
    method OnFreshStream {args} {
        foreach sid [dict keys $Sessions] {
            # A sent file the receiver confirmed is done; only its
            # terminate was still to come.
            if {[dict get $Sessions $sid state] eq "done"} {
                $self Teardown $sid
                continue
            }
            set waiting [expr {[dict get $Sessions $sid state] eq "keys"}]
            dict set Sessions $sid peer_ended 1
            $self Fail $sid "stream lost" "" $waiting
        }
        if {!$Swept} {
            set Swept 1
            $self SweepP2pCache
        }
    }

    # What a crash left under attachments/p2p: a receive's .part, a JET
    # send's staged .enc (and the .part of its atomic write). Teardown
    # deletes them, but a process that died mid-transfer never ran it.
    # Swept once, at the first <Ready>, sparing what a live session holds
    # and the starts kept for a resume (p2p_partial, MaybeKeepPartial): this
    # account's and every other's, which share the directory (backend
    # p2pHeld). With an account whose files cannot be told, none is deleted.
    method SweepP2pCache {} {
        if {[catch {file join [$client file Root -cache-dir] attachments p2p} dir]} return
        if {![file isdirectory $dir]} return
        set files [glob -nocomplain -directory $dir -types f -- *.part *.enc]
        if {![llength $files]} return
        set keep [$self HeldFiles]
        set backend [$client cget -owner]
        if {$backend ne "" && [catch {lappend keep {*}[$backend p2pHeld [$client AccountKey]]} err]} {
            jlog inform "direct transfers: what a crash left is not swept: $err"
            return
        }
        foreach f $files {
            if {[file normalize $f] in $keep} continue
            catch {file delete -- $f}
        }
    }

    # The files under attachments/p2p this account holds: its sessions' and
    # the starts it kept.
    method HeldFiles {} {
        set held {}
        dict for {sid s} $Sessions {
            foreach k {part wirepath} {
                if {[dict get $s $k] ne ""} { lappend held [file normalize [dict get $s $k]] }
            }
        }
        dict for {k p} [$self StateList p2p_partial] { lappend held [file normalize $p] }
        return $held
    }

    method Teardown {sid} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        foreach t {timer offer_timer done_timer verify_timer term_timer} {
            catch {tacky::clock after cancel [dict get $s $t]}
        }
        catch {close $Fd($sid)}
        unset -nocomplain Fd($sid)
        $self DropPc $sid
        if {[dict get $s ibb_sid] ne "" && [$self HaveIbb]} {
            if {[dict get $s direction] eq "send" && [dict get $s state] ni {flushing done}} {
                catch {$client ibb close -sid [dict get $s ibb_sid]}
            }
            catch {$client ibb forget -sid [dict get $s ibb_sid]}
        }
        # The ciphertext staged for a JET send, and a .part left behind.
        if {[dict get $s jet] && [dict get $s direction] eq "send"
                && [dict get $s wirepath] ne "" && [dict get $s wirepath] ne [dict get $s path]} {
            catch {file delete -- [dict get $s wirepath]}
        }
        # A .part kept for a resume (MaybeKeepPartial) stays.
        if {[dict get $s part] ne "" && [file exists [dict get $s part]] && ![dict get $s keep_part]} {
            catch {file delete -- [dict get $s part]}
        }
        dict unset Sessions $sid
        if {[dict exists $RowBySid $sid]} {
            tacky::clock after $ROW_MEMORY_MS [mymethod ForgetRow $sid]
        }
    }

    method ForgetRow {sid} { dict unset RowBySid $sid }

    # =========================================================================
    # The announcement's other end (message.tcl asks)
    # =========================================================================

    # {chat ts peer} of the row this device made for the offer $sid (peer:
    # the full JID that offered it), or "".
    method RowForSid {sid} {
        if {[dict exists $RowBySid $sid]} { return [dict get $RowBySid $sid] }
        return ""
    }

    # The pc a page's report is for (calls.tcl RemotePc), "" when none.
    method RemotePc {sid} {
        if {![dict exists $Sessions $sid]} { return "" }
        return [dict get $Sessions $sid pc]
    }

    # =========================================================================
    # Helpers
    # =========================================================================

    method NewSession {sid peer initiator direction} {
        return [dict create sid $sid peer $peer initiator $initiator direction $direction \
            transfer_id "" chat "" oid "" row_ts "" name "" size 0 mime "" \
            path "" wirepath "" wiresize 0 part "" transport "" transports {} \
            content_name "" pc "" channel_open 0 ibb_sid "" ibb_block $IBB_BLOCK \
            jet 0 jet_profile "" cipher "" key "" iv "" security "" desc "" offer "" \
            seal 0 dtls_device "" dtls_trust "" \
            omemo_device "" omemo_trust "" omemo_fp "" thumb "" thumb_fetch "" \
            sent 0 received 0 window 0 state new offered_hashes {} remote_hashes {} \
            wire_hash "" verify_timer "" content_creator initiator \
            senders initiator range_offset 0 keep_part 0 resume_key "" \
            timer "" offer_timer "" done_timer "" term_timer "" peer_ended 0 cmd "" \
            replacing_dc 0 relay_only 0 \
            s5b_sid "" s5b_route "" s5b_local {} s5b_remote {} s5b_dst_ours "" \
            s5b_dst_theirs "" s5b_used "" s5b_peer_used "" s5b_dial "" s5b_queue {} \
            s5b_dialed "" s5b_inbound "" s5b_chan "" s5b_gen 0 s5b_gather "" \
            s5b_wait "" s5b_decided 0 s5b_loopback 0 s5b_relay 0]
    }

    method NewSid {} {
        binary scan [tacky::omemo::random 16] H* hex
        return "ft-$hex"
    }

    # The host-facing name of a transport: p2p for the data channel.
    method TransportName {transport} {
        return [expr {$transport eq "datachannel" ? "p2p" : $transport}]
    }

    # The <file/> of our initiate: an offer's (the file we send: its hash,
    # its thumbnail) or a request's (XEP-0234 §5, the file we want: the
    # hashes it was offered with, and a <range/> when we hold its start).
    method DescriptionNode {s} {
        set request [expr {[dict get $s direction] eq "recv"}]
        return [j description -ns $NS_FT {
            j file -ns $NS_FT {
                j media-type -ns $NS_FT -body [dict get $s mime]
                j name -ns $NS_FT -body [dict get $s name]
                j size -ns $NS_FT -body [dict get $s size]
                if {$request} {
                    foreach pair [dict get $s offered_hashes] {
                        j hash -ns $NS_HASHES -algo [lindex $pair 0] -body [lindex $pair 1]
                    }
                    if {[dict get $s range_offset] > 0} {
                        j range -ns $NS_FT -offset [dict get $s range_offset]
                    }
                } elseif {[dict get $s wire_hash] ne ""} {
                    j hash -ns $NS_HASHES -algo sha-256 -body [dict get $s wire_hash]
                }
                set t [dict get $s thumb]
                if {$t ne ""} {
                    set dims {}
                    foreach k {width height} {
                        set v [dict get $t $k]
                        if {[::tacky::xmpp::isint $v] && $v > 0} { lappend dims -$k $v }
                    }
                    j thumbnail -ns $NS_THUMBS -uri cid:[dict get $t cid] \
                        -media-type [dict get $t mime] {*}$dims
                }
            }
        }]
    }

    # The receiver's .part under the cache dir. The sid is the peer's word
    # and could be `../x` or an absolute path, so the name is a random one
    # of ours, kept for the session (a replaced transport reopens it).
    method OpenPart {sid} {
        set dir [file join [$client file Root -cache-dir] attachments p2p]
        file mkdir $dir
        set part [dict get $Sessions $sid part]
        if {$part eq ""} { set part [file join $dir [$self NewSid].part] }
        # A resumed file keeps its first `received` bytes, and nothing past
        # them: the sender goes on from there.
        set keep [dict get $Sessions $sid received]
        if {$keep > 0 && [file isfile $part]} {
            set fd [open $part {WRONLY CREAT}]
            fconfigure $fd -translation binary
            chan truncate $fd $keep
            seek $fd $keep
            set Fd($sid) $fd
        } else {
            dict set Sessions $sid received 0
            set Fd($sid) [open $part wb]
        }
        dict set Sessions $sid part $part
        return $part
    }

    # A replaced transport starts the bytes over from where the session
    # started (the <range/> offset, 0 for a fresh one): the .part is
    # truncated there and the count reset.
    method RestartPart {sid} {
        catch {close $Fd($sid)}
        unset -nocomplain Fd($sid)
        dict set Sessions $sid received [dict get $Sessions $sid range_offset]
        return [$self OpenPart $sid]
    }

    # A JET send's ciphertext, staged under the cache dir.
    # A piece at a time (media_encrypt_file): a 720 MB file is never held
    # whole.
    method EncryptToCache {sid path key iv} {
        set dir [file join [$client file Root -cache-dir] attachments p2p]
        file mkdir $dir
        set tmp [file join $dir $sid.enc]
        ::tacky::omemo::media_encrypt_file $key $iv $path $tmp
        return $tmp
    }

    # The sha-256 of a file's bytes, base64 as XEP-0300 carries it.
    method WireHash {sid path} {
        if {[catch {sha256_file_b64 $path} h]} { return "" }
        return $h
    }

    # An offer of ours waiting for the receiver's answer: the offer
    # timeout, not the connect timer's minute, which would run on into
    # the transport's retries while the receiver still shows Accept.
    # Unanswered by then, the session is
    # ended `timeout`, which ends the receiver's offer (`expired`), and
    # the file goes by upload (OnUnanswered).
    method ArmOfferWait {sid} {
        $self CancelConnectTimer $sid
        dict set Sessions $sid timer [tacky::clock after [$self OfferWaitMs] [mymethod OnOfferUnanswered $sid]]
    }

    method OfferWaitMs {} {
        if {$OFFER_WAIT_MS ne ""} { return $OFFER_WAIT_MS }
        return [tacky_offer_timeout_ms $client]
    }

    method OfferTtlMs {} {
        if {$OFFER_TTL_MS ne ""} { return $OFFER_TTL_MS }
        return [expr {[tacky_offer_timeout_ms $client] + $OFFER_SLACK_MS}]
    }

    method OnOfferUnanswered {sid} {
        if {![dict exists $Sessions $sid]} return
        dict set Sessions $sid timer ""
        if {[dict get $Sessions $sid state] ne "offering"} {
            $self OnConnectTimeout $sid
            return
        }
        $self Fail $sid "the offer was not answered within [expr {[$self OfferWaitMs] / 1000}] s" \
            timeout [expr {[dict get $Sessions $sid direction] eq "send"}]
    }

    method ArmConnectTimer {sid} {
        $self CancelConnectTimer $sid
        dict set Sessions $sid timer [tacky::clock after $CONNECT_TIMEOUT_MS [mymethod OnConnectTimeout $sid]]
    }

    method CancelConnectTimer {sid} {
        if {![dict exists $Sessions $sid]} return
        catch {tacky::clock after cancel [dict get $Sessions $sid timer]}
        dict set Sessions $sid timer ""
    }

    # The connect timer's slot holds the stall watch once bytes may move;
    # every byte that moves (Progress) re-arms it.
    method ArmStallTimer {sid} {
        $self CancelConnectTimer $sid
        dict set Sessions $sid timer [tacky::clock after [$self StallMs $sid] [mymethod OnStall $sid]]
    }

    method StallMs {sid} {
        expr {$STALL_TIMEOUT_MS + ([dict get $Sessions $sid direction] eq "recv" ? $STALL_SLACK_MS : 0)}
    }

    method OnStall {sid} {
        if {![dict exists $Sessions $sid]} return
        dict set Sessions $sid timer ""
        if {[dict get $Sessions $sid state] ne "active"} return
        $self OnTransportFailed $sid "no byte moved for [expr {[$self StallMs $sid] / 1000}] s"
    }

    method OnConnectTimeout {sid} {
        if {![dict exists $Sessions $sid]} return
        if {[dict get $Sessions $sid state] in {active flushing verifying complete done offered}} return
        $self OnTransportFailed $sid "no transport within [expr {$CONNECT_TIMEOUT_MS / 1000}] s"
    }

    method SendTerminate {sid peer reason {detail ""}} {
        set jingle [j jingle -ns $NS_JINGLE -action session-terminate -sid $sid {
            j reason {
                j $reason
                if {$detail ne ""} { j #as-is $detail }
            }
        }]
        $client iq request -type set -to $peer -payload $jingle
    }

    # The full JID a session is latched to, exactly.
    method PeerMatches {sid from} {
        if {![dict exists $Sessions $sid] || ![jid valid $from]} { return 0 }
        return [expr {[jid norm [dict get $Sessions $sid peer]] eq [jid norm $from]}]
    }

    method AckIq {stanza} {
        lassign [xsearch $stanza -get {@from @id}] from id
        set ackArgs [list -type result -id $id]
        if {$from ne ""} { lappend ackArgs -to $from }
        $client write [j iq {*}$ackArgs]
    }

    # An IQ error (calls.tcl jingle_iq_error). RFC 6120 §8.3.3.18: a
    # resource-constraint is worth a retry later.
    method IqError {stanza condition} {
        jingle_iq_error $client $stanza $condition \
            [expr {$condition eq "resource-constraint" ? "wait" : "cancel"}]
    }

    # The live sessions, for the suites: sid -> dict.
    method sessions {} { return $Sessions }
}

# The url a directly transferred file is filed under: the sha-256 of its
# bytes as stored, base64 from XEP-0300 made url-safe, and the name with its
# extension, which kind detection reads.
proc p2p_url {hashB64 name} {
    set hex [binary encode hex [binary decode base64 $hashB64]]
    return "p2p:$hex/[attachment_display_name $name]"
}

# The block-size a responder answers an offered one with (XEP-0261 §2): the
# offer when XEP-0047 allows it, 65535 for a larger one (a responder may
# answer smaller), the default for none or nonsense.
proc ibb_answer_block {offered default} {
    if {![::tacky::xmpp::isint $offered] || $offered < 1} { return $default }
    return [expr {min($offered, 65535)}]
}

# lsort -command: the higher XEP-0260 priority first.
proc s5b_by_priority {a b} {
    set pa [dict get $a priority]
    set pb [dict get $b priority]
    return [expr {$pa > $pb ? -1 : $pa < $pb ? 1 : 0}]
}

# The candidate of $list with cid $cid, "" for none (or `error`).
proc s5b_find {list cid} {
    foreach c $list {
        if {[dict get $c cid] eq $cid} { return $c }
    }
    return ""
}

proc is_p2p_url {url} {
    return [string match -nocase "p2p:*" $url]
}

# A Jingle reason as a host reads it: what the row's fail_reason and the
# transfer's -error say.
proc reason_word {reason} {
    switch -- $reason {
        decline { return declined }
        cancel  { return cancelled }
        default { return $reason }
    }
}
