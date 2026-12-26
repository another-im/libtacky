# Peer-to-peer file transfer: XEP-0234 Jingle File Transfer over a WebRTC
# data channel (XEP-0343 as Conversations speaks it), then SOCKS5
# bytestreams (XEP-0260 over XEP-0065: direct candidates and the server's
# proxy; the section "SOCKS5 Bytestreams" below, the mechanics in s5b.tcl),
# with in-band bytestreams (XEP-0261 over XEP-0047) as the floor; the
# account's order of the three is `set_transports`'.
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
# The announcement (directs.tcl Announce, once `send`'s -command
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
# compute (io.tcl's hash_check: sha-256, sha-512, sha3-256, sha3-512,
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
# with a device advertising NS_DTLS_SEAL: see direct/datachannel.tcl.

package require tacky::media

tacky::type tacky_jinglefile {
    option -client -readonly yes

    typevariable NS_JINGLE  urn:xmpp:jingle:1
    typevariable NS_FT      urn:xmpp:jingle:apps:file-transfer:5
    typevariable NS_DC      urn:xmpp:jingle:transports:webrtc-datachannel:1
    typevariable NS_IBB     urn:xmpp:jingle:transports:ibb:1
    typevariable NS_S5B     urn:xmpp:jingle:transports:s5b:1
    typevariable NS_JET     urn:xmpp:jingle:jet:0
    typevariable NS_JET_OMEMO urn:xmpp:jingle:jet-omemo:0
    # JET-OMEMO 2, libtacky's own profile (docs/proposals/jet-omemo-2.md):
    # the transport secret in an OMEMO 2 envelope.
    typevariable NS_JET_OMEMO2 https://ns.another.im/jingle/jet-omemo/2
    # A data-channel session's DTLS fingerprint sealed with OMEMO, as a
    # call's is (calls.tcl, "OMEMO-verified DTLS"): advertised by a device
    # that seals its own and wants the peer's sealed.
    typevariable NS_DTLS_SEAL https://ns.another.im/jingle/dtls-omemo/0
    typevariable NS_THUMBS  urn:xmpp:thumbs:1
    typevariable JET_CIPHER urn:xmpp:ciphers:aes-128-gcm-nopadding:0
    typevariable JET_CIPHER_256 urn:xmpp:ciphers:aes-256-gcm-nopadding:0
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
    # How long a send in an OMEMO chat whose keys are still being fetched
    # waits for them (state `keys`) before the file goes by upload; as long
    # as a retraction is held for them (message.tcl RetractionHoldMs).
    typevariable KEYS_WAIT_MS      30000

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
    # Offers received, kept so their file can be asked for again (Request).
    # Only a successful receive removes one, and declined, expired and
    # failed ones stay after their rows, so the oldest rows' go first past
    # this; an offer that old is asked for again by an upload, not a
    # request. 128 is twice the sent side's, since a declined one is kept.
    typevariable OFFER_MAX    128
    typevariable PARTIALS_MAX 8

    variable client
    variable SeenInitiates {} ;# {key ms} per session-initiate read, oldest first

    # The parts. What a host calls has a line of its own (tools/api reads it).
    component sessions
    delegate method cancel to sessions
    foreach name {
        live_count HandleSessionInfo HandleSessionTerminate Fail OnFreshStream HeldFiles
        Teardown RowForSid NewSession PeerMatches AckIq IqError sessions
    } { delegate method $name to sessions }
    component peers
    foreach name {
        HaveDataChannel AdvertiseDataChannel HaveJet CanJet HaveJet2 HaveSeal SealWanted
        JetProfile PeerFeatures Transports target refusal TransportOrder
    } { delegate method $name to peers }
    component offers
    delegate method send to offers
    foreach name {
        JetKeys OnOmemoKeys ShipInitiate HandleSessionAccept TakeRange WireHash OfferWaitMs
    } { delegate method $name to offers }
    component arrivals
    delegate method accept to arrivals
    delegate method decline to arrivals
    foreach name {
        HandleSessionInitiate ShipAccept OfferTtlMs
    } { delegate method $name to arrivals }
    component resume
    foreach name {
        Request HandleRequest KeepOffer KeepSent TakePartial MaybeKeepPartial StateGet
        StatePut StateDrop StateList
    } { delegate method $name to resume }
    component bytes
    foreach name {
        shut OpenWire AllSent SentEverything OnBytes Verify Done OpenPart RestartPart feed
        gone
    } { delegate method $name to bytes }
    component jet
    delegate method Jet2Security to jet
    delegate method OpenJet2 to jet
    component switching
    foreach name {
        ReplaceWithIbb EndDataChannels HandleTransportReplace HandleTransportAccept
        HandleTransportReject SendTransportVerdict NextTransport OnTransportFailed Pick
        ShipReplace
    } { delegate method $name to switching }
    component datachannel
    delegate method HandleTransportInfo to datachannel
    delegate method RemotePc to datachannel
    component socks5
    delegate method proxy to socks5
    delegate method proxies to socks5
    delegate method socksUp to socks5
    delegate method socksDown to socks5
    delegate method HandleS5bInfo to socks5
    delegate method PickProxy to socks5
    component inband

    constructor args {
        $self configurelist $args
        set client $options(-client)
        install sessions using tacky_jinglefile_sessions $self.sessions -client $client -facade $self
        install peers using tacky_jinglefile_peers $self.peers -client $client -facade $self
        install offers using tacky_jinglefile_offers $self.offers -client $client -facade $self -sessions $sessions
        install arrivals using tacky_jinglefile_arrivals $self.arrivals -client $client -facade $self -sessions $sessions
        install resume using tacky_jinglefile_resume $self.resume -client $client -facade $self -sessions $sessions
        install bytes using tacky_jinglefile_bytes $self.bytes -client $client -facade $self -sessions $sessions
        install jet using tacky_jinglefile_jet $self.jet -client $client -facade $self -sessions $sessions
        install switching using tacky_jinglefile_switching $self.switching -client $client -facade $self -sessions $sessions
        install datachannel using tacky_jinglefile_datachannel $self.datachannel -client $client -facade $self -sessions $sessions
        install socks5 using tacky_jinglefile_socks5 $self.socks5 -client $client -facade $self -sessions $sessions
        install inband using tacky_jinglefile_inband $self.inband -client $client -facade $self -sessions $sessions
        $client ask answer pcOf jinglefile [mymethod RemotePc]
        # A component may have no calls.
        if {[$client has calls]} { $client calls signalling claim $self }
        $client caps addFeature $NS_FT
        $client caps addFeature $NS_IBB
        $self AdvertiseDataChannel
        $self socksUp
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
        catch {$client ask forget jinglefile}
        catch {$client calls signalling unclaim $self}
        catch {$client bus unsubscribe $self}
        foreach sid [$sessions ids] {
            catch {$self Teardown $sid}
        }
        # Teardown arms the row memory's ForgetRow, and the offer and
        # connect clocks of sessions it did not reach would fire too: all
        # into a command gone with this instance (calls.tcl has the proc).
        cancel_instance_timers $selfns
        $self socksDown
        catch {$sessions destroy}
        catch {$peers destroy}
        catch {$offers destroy}
        catch {$arrivals destroy}
        catch {$resume destroy}
        catch {$bytes destroy}
        catch {$jet destroy}
        catch {$switching destroy}
        catch {$datachannel destroy}
        catch {$socks5 destroy}
        catch {$inband destroy}
    }

    # The part a transport is (switching.tcl has the face).
    method way {transport} {
        switch -- $transport {
            datachannel { return $datachannel }
            socks5      { return $socks5 }
            ibb         { return $inband }
        }
    }

    # Whether a Jingle IQ is ours: a session we hold, or an initiate with
    # a file-transfer description.
    method ClaimsJingle {jingle sid from} {
        if {[$sessions holds $sid]} { return 1 }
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
                    [$sessions get $sid senders]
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
        $client iq request -type set -to [$sessions get $sid peer] -payload $jingle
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
}

# Its parts (direct/README.md). The type's namespace is there by now.
foreach part {
    sessions.tcl peers.tcl offers.tcl arrivals.tcl resume.tcl bytes.tcl jet.tcl
    switching.tcl datachannel.tcl socks5.tcl inband.tcl
} {
    source [file join [file dirname [info script]] direct $part]
}
unset part
