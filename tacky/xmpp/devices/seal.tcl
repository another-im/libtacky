# tacky_pte_seal - our own XEP-0477 (PTE) mechanism, https://ns.another.im/sealed/1: the
# seal every private node of the account is encrypted under (the sync
# store's tiers; the synced lists below; pubsub.tcl's
# encryptItem), the keys it is sealed to, and the one way a list of the
# account is kept in step with its other devices.
#
# None of these nodes has a XEP, so the namespaces are ours and said so
# (ROBOTS.md rule 8). What each node's items carry is a PTE item (pte.tcl) under
# our mechanism:
#
#   <encrypted xmlns='urn:xmpp:pte:0' by='<account bare JID>'
#              type='https://ns.another.im/sealed/1'>
#     <sealed xmlns='https://ns.another.im/sealed/1' ts='RFC3339' usec='N'>
#       <payload iv='B64'>B64 of AES-256-GCM(plaintext) || tag</payload>
#       <key rid='DEVICE'>B64 of the content key sealed to DEVICE</key>...
#       <sig by='DEVICE'>B64 XEdDSA signature by DEVICE's OMEMO identity</sig>
#     </sealed>
#   </encrypted>
#
# where the plaintext is the XML of the item's real payload. Sealed so only
# the account's own devices read it (the server and anyone it shows the node
# to do not), and signed so only one of them can have written it.
#
#   Sealing (::xmpp::client::pte_seal::seal): a fresh 32-byte content key
#   and 12-byte IV; the plaintext (UTF-8) under AES-256-GCM, the associated
#   data
#     "https://ns.another.im/sealed/1" 0x00 <node> 0x00 <item id> 0x00 <stamp in
#     microseconds, decimal>
#   so neither the node, the item, nor the stamp can be changed; the
#   content key sealed to each recipient's seal key (https://ns.another.im/drafts-keys/0,
#   below) with tackycrypto box_seal (the push envelope: X25519,
#   HKDF-SHA256, AES-256-GCM) under the label "https://ns.another.im/sealed/1 key"; and
#   the whole signed by this device's OMEMO identity (omemo sign) over
#   (::xmpp::client::pte_seal::sigMessage)
#     "https://ns.another.im/sealed/1" 0x00 <account bare JID> 0x00
#       <signing device id, 4 bytes big-endian> <node> 0x00 <item id> 0x00
#       <stamp in microseconds, decimal> 0x00
#     and then, each with a 4-byte big-endian length in front: the IV,
#     the ciphertext, the number of <key/>s, and for each <key/> in order
#     its rid (4 bytes big-endian) and its sealed key
#   so neither the node, the item, the stamp, the content nor the
#   recipients can be moved, altered or added to: an item copied into
#   another node, or under another id, does not verify. This device is
#   always a recipient, with every own device whose seal key verifies and
#   that OMEMO would encrypt to (SealRecipients).
#
#   Reading: an item is applied only when the PTE element is well formed
#   (exactly one mechanism element, `by` a bare JID, a `type`), `by` is this
#   account's bare JID (pteEnvelope; whatever the server put in the event's
#   from), `type` is https://ns.another.im/sealed/1 -- an item under another
#   mechanism, OMEMO 2 say, is refused: a ratchet opens it once per device,
#   and these nodes are read again at every connect -- the signature
#   verifies under the identity OMEMO holds for the signing device of ours
#   (omemo verify) and OMEMO would encrypt to that device (this one; or one
#   trusted, or undecided under blind trust while no device of ours is
#   verified: the rule an item is sealed under, OwnDeviceTrusted), and it
#   then opens with this device's key. Anything else is refused with a fixed
#   reason, never the content; one that is merely not sealed to this device
#   (it joined later), or signed by a device that may be ours whose key OMEMO
#   has not seen yet (on our list, or no list of ours in yet: its bundle is
#   still on the way at a connect), is told apart (UNREADABLE), and read
#   again when our own devices change (omemo <TrustList> for our JID). The
#   nodes are whitelist,
#   so no contact writes them, but the server does, and it holds every
#   device's public seal key (it serves the keys node), so it could seal an
#   item of its own making to our devices; that is why a sealed item without
#   a signature is refused as well.
#
#   The server can still hand back an older item this device itself sealed
#   (a replay of the node's past): a synced list, or the old mute list
#   mute.tcl reads once to move, no newer than the one here is never applied (their
#   stamps, which the signature covers).
#
#   A device without an OMEMO identity (or a build without OMEMO) cannot
#   seal: sealFor says so once a connection, by its caller's name, and
#   returns nothing to publish. No key is ever logged.
#
#   Sealing again (Reseal): an item is sealed to the recipients of the
#   moment, so a device of ours that publishes its key later could read
#   nothing already on the server, and drafts and pins, which change rarely
#   and per chat, would never come across. So whenever the recipients grow
#   -- a key of ours arrives (an event, or the read at <Ready>), a key's
#   device becomes one OMEMO encrypts to (its key pinned, the user trusting
#   it, blind trust switched on: omemo <TrustList> for our JID, <BlindTrust>)
#   -- this device reads every node declared resealable (the synced lists,
#   the sync store's tiers) and puts up again each item
#   it can open (under the node's signer rule: what it would not take, it
#   does not vouch for) that lacks a <key/> for one of today's recipients:
#   the same text under the same stamp, so no device takes the copy for a
#   newer change, sealed to today's recipients and to the devices it was
#   sealed to before whose keys still verify (they had it; and a device of
#   ours that disagrees about one of them does not seal it away again,
#   which would have the two take turns), signed by this device. With
#   several devices of ours online each waits a random 0.5 to 5 s
#   (RESEAL_JITTER_MS) and reads the node only then, so the first one's copy
#   is usually what the others find, already carrying the new key, and
#   leave. The triggers of one turn are one check; the recipients a pass
#   covered are kept in the module store (`chatsync` reseal_covered), so a
#   check after them (a reconnect, another key event) reads nothing, and a
#   device that left the recipients and comes back is sealed to again.
#   Once the user has verified a device of ours, blind trust no longer
#   covers the others: a new device is then sealed to only once trusted.
#   A node's owner may hold the newer truth of an item (mute.tcl's
#   drafts, kept per chat with their stamps): it declares a -current
#   command, asked before an item goes up again (`check`: 1 to seal it
#   again, 0 to leave it; the owner may put its own newer copy up instead)
#   and told once the copy is up (`sealed`), so it can mend a change made
#   while the pass ran (a newer edit or a clear the copy went over).
#
#   https://ns.another.im/drafts/1, the first <draft/> envelope, is neither
#   written nor opened since 1.4.0: no tagged release wrote that name
#   (v0.9.9-alpha3 to v1.0.0-alpha4 wrote it under older prefixes, which
#   are in what it binds), and such an envelope is refused as any element
#   that is not a <sealed/> of sealed/1 (docs/protocol/drafts-1.md).
#
# The keys node:
#
#   https://ns.another.im/drafts-keys/0  one item per device, id = its OMEMO device id,
#     in clear (public keys, signed):
#       <key xmlns='https://ns.another.im/drafts-keys/0' device='N'>
#         <pub>B64 X25519 public key</pub><sig>B64 XEdDSA signature</sig>
#       </key>
#     Each device's seal key, the one every sealed item's content key is
#     sealed to: an X25519 pair of its own, made the way the push envelope
#     key is (keypair.tcl) but never the same key. Named for the drafts,
#     which were sealed first; kept, with the device ids it was published
#     under, in the module store under `chatsync` (drafts_private_key,
#     drafts_public_key, drafts_key_devices), where it has been since then.
#     sig is the device's OMEMO identity key over
#       "https://ns.another.im/drafts-keys/0" 0x00 <account bare JID> 0x00
#         <device id, 4 bytes big-endian> <pub>
#     (::xmpp::client::pte_seal::keyMessage), so the server cannot slip a key
#     of its own in: a key is sealed to only when that signature verifies
#     under the identity OMEMO holds for that device of ours and OMEMO would
#     encrypt to that device. Read on <Ready>, and kept in step by the
#     node's PEP events after (a key in, a key retracted, the node purged or
#     deleted: OnKeysEvent), and read again a few times while an own device
#     trusted here has no key in it (AskMissingKeys: an event missed);
#     this device's key is published after the node answers, or when OMEMO
#     makes its identity
#     (omemo <IdentityReady>). The node is published XEP-0223 style
#     (whitelist, persistent) and its namespace is in our caps with +notify,
#     beside urn:xmpp:pte:0 and https://ns.another.im/sealed/1 (XEP-0477 §5: the wrapper
#     and the mechanism we speak).
#
# The synced lists (`sync`, tacky_pte_list below): one item, id `current`,
# the whole list each time, sealed, stamped with the list's own stamp in
# microseconds. Until 1.3.10 the module that owns the data kept its list in
# step through such a node; since 1.4.0 every one of them lives in the sync
# store (sync.tcl, one entry per element) and its node is a -legacy list,
# read once for the move and then retired, the node deleted by sync.tcl
# (OldRun, docs/protocol/sync-0.md 7.5) once it was read here (old_read):
#
#   https://ns.another.im/chatpins/0      the chat list's pinned chats (chatlist.tcl)
#   https://ns.another.im/chatunread/0    chats marked unread (chatlist.tcl)
#   https://ns.another.im/folders/0       groups of rooms with no bookmark (chatlist.tcl)
#   https://ns.another.im/omemo-chats/0   the per-chat OMEMO switch and mode (omemo.tcl)
#   https://ns.another.im/omemo-trust/0   the user's OMEMO trust decisions (omemo.tcl),
#                             merged per device rather than replaced
#   https://ns.another.im/autofetch-senders/0  the senders trusted for auto-download
#                             (file.tcl)
#   https://ns.another.im/matrix-verified/0, matrix-secrets/0  the verified Matrix
#                             users and the cross-signing seeds (matrix.tcl)
#
# Each is read under -signer verified: an item counts only when this device
# or another of ours the user verified signed it (OwnDeviceVerified: for
# our own devices, one trusted here; since 1.4.0 only a comparison trusts
# one), never one blind trust alone takes (a device the server added to
# our list would be one). The
# older auto-download hosts list (https://ns.another.im/autofetch/0) is
# neither read nor written.
#
# The sync store (sync.tcl) declares its three tiers resealable, each under
# its own rules: https://ns.another.im/sync/0 (signer and recipients
# usable), ...sync/0#verified (signer verified, recipients usable) and
# ...sync/0#secret (signer and recipients compared, sealed again only to a
# device whose codes the user compared). Since 1.4.0 the lists above move into the
# store's tiers as one entry per element (docs/protocol/sync-0.md
# section 7.4). The owner then keeps its old node as a -legacy list: read
# once, at its `want`, under the old rules, never written, no +notify, no
# PEP events; and `retire`s it once its list is in the store (the whole
# move: sync.tcl's header). A read of it that failed is no read: the
# owner moves nothing that session (-settled is not called, -unread is)
# and reads it again at the next.
#
# Internal (no verbs; mute.tcl, pubsub.tcl and the lists' owners):
#   $client pte_seal sealFor $what $node $itemId $ts $text ?usable|compared?
#       -> PTE node or ""
#   $client pte_seal seal $node $itemId $ts $text ?usable|compared?
#       -> PTE node or "", silently
#   $client pte_seal pteEnvelope $encNode   -> the <sealed/>, or an error
#   $client pte_seal openPte $node $itemId $encNode -> {ts text}, or an error
#   $client pte_seal openSealed $context $ts $node ?usable|verified|compared? -> text,
#       or an error (errorcode {TACKY_PTE_SEAL REFUSED|UNREADABLE|UNVERIFIED})
#   $client pte_seal sync $name -node NS ... -> a tacky_pte_list
#   $client pte_seal publish $name          (the list $name to its node)
#   $client pte_seal want $name             (a -lazy or -legacy list read now, once a session)
#   $client pte_seal nodeTs $name           (the newest stamp its node showed)
#   $client pte_seal retire $name           (the list dropped for good: its
#       handlers, caps feature and re-seal gone; the name's calls do nothing)
#   $client pte_seal resealable $node $maxItems ?signer? ?recipients? ?current?
#       (its items sealed again for a new recipient; `sync` declares each tier;
#       current: {*}$current check $id $ts $text $itemNode -> 0|1 before,
#       {*}$current sealed $id $ts once the copy is up)

tacky::type tacky_pte_seal {
    option -client -readonly yes

    typevariable NS_SEALED1 https://ns.another.im/sealed/1
    typevariable NS_PTE urn:xmpp:pte:0
    typevariable NS_KEYS https://ns.another.im/drafts-keys/0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    # The module store the seal key has always been kept under.
    typevariable STORE chatsync

    variable client
    # 1 once this connection logged that something stays here for want of an
    # OMEMO identity.
    variable NoSealLogged 0
    # 1 once this connection logged that the server keeps nothing private.
    variable NoPepLogged 0
    # device -> {pub P sig S}: the seal keys our keys node holds, raw bytes,
    # as read; checked each time an item is sealed (SealRecipients).
    variable DraftKeys {}
    # This device's seal keypair once read or made (DraftKeypair).
    variable KeyPair ""
    # name -> the tacky_pte_list kept in step for it.
    variable Lists {}
    # node -> {max N signer usable|verified|compared}: the nodes whose items are
    # sealed again when an own device becomes a recipient (resealable).
    variable Resealable {}
    # 1 while the session is up and the keys node has been read.
    variable Up 0
    # The pending recipients check (after idle), and the re-seal pass waiting
    # out its jitter; "" for none.
    variable CheckToken ""
    variable ResealToken ""
    # The pass running, {serial S target RIDS pending N ok 0|1 count N}, ""
    # for none; and 1 when a check was asked for while it ran.
    variable Pass ""
    variable PassSerial 0
    variable Again 0
    # device -> how often this connection read the keys node again for that
    # own device (AskMissingKeys), and the read waiting out its delay.
    variable KeysAsked {}
    variable KeysToken ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS_KEYS -own-only [mymethod OnKeysEvent]
        $client caps addFeature $NS_KEYS+notify
        # XEP-0477: we read and write PTE items, under our own mechanism.
        $client caps addFeature $NS_PTE
        $client caps addFeature $NS_SEALED1
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
        $client bus subscribe $self omemo:<IdentityReady> [mymethod PublishOwnKey]
        # What may make an own device a recipient: a key of ours pinned, a
        # trust decision, blind trust switched on (omemo.tcl tells each of
        # those as <TrustList> for our JID, or <BlindTrust>).
        $client bus subscribe $self omemo:<TrustList> [mymethod OnTrustList]
        $client bus subscribe $self omemo:<BlindTrust> [mymethod ScheduleCheck]
        $client bus subscribe $self omemo:<SelfReady> [mymethod ScheduleCheck]
    }

    destructor {
        tacky::clock after cancel $CheckToken
        tacky::clock after cancel $ResealToken
        tacky::clock after cancel $KeysToken
        dict for {name list} $Lists { catch {$list destroy} }
        catch {$client pubsub unhandler $NS_KEYS}
        catch {$client bus unsubscribe $self}
    }

    # Before the lists' own reads (this module is installed ahead of their
    # owners): the keys come back first, so a list published on its read is
    # sealed to every own device already known.
    method OnReady {args} {
        set NoSealLogged 0
        set NoPepLogged 0
        $self OnDown
        # An anonymous account has nothing of its own in
        # PEP to read, nor any list to seal.
        if {![catch {$client anonymous} anon] && $anon} return
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS_KEYS
        }] -command [mymethod OnKeysResult]
    }

    # -- the synced lists ------------------------------------------------

    # A list of the account kept in step with its other devices through
    # node -node (tacky_pte_list's options); made once per name.
    method sync {name args} {
        if {[dict exists $Lists $name]} {
            error "a list named $name is synced already"
        }
        set list [tacky_pte_list ${selfns}::list_[string map {- _} $name] \
            -client $client {*}$args]
        dict set Lists $name $list
        # A legacy node is only read, never written: nothing to seal again.
        if {![$list cget -legacy]} {
            $self resealable [$list cget -node] 1 [$list cget -signer] [$list cget -recipients]
        }
        return $list
    }

    # The list $name dropped for good (its owner moved it into the sync
    # store): its handlers, caps feature and re-seal declaration go with it,
    # and publish, want, nodeTs and settling of the name do nothing (0).
    method retire {name} {
        if {![dict exists $Lists $name]} return
        set list [dict get $Lists $name]
        dict unset Lists $name
        set node [$list cget -node]
        if {![$list cget -legacy]} {
            dict unset Resealable $node
            catch {$client caps removeFeature $node+notify}
        }
        $list destroy
    }

    method publish {name} {
        if {[dict exists $Lists $name]} { [dict get $Lists $name] publish }
    }

    method want {name} {
        if {[dict exists $Lists $name]} { [dict get $Lists $name] want }
    }

    method nodeTs {name} {
        if {![dict exists $Lists $name]} { return 0 }
        return [[dict get $Lists $name] nodeTs]
    }

    method settling {name} {
        if {![dict exists $Lists $name]} { return 0 }
        return [[dict get $Lists $name] settling]
    }

    # -- the envelope ----------------------------------------------------

    # The PTE item payload for $text in item $itemId of $node: <encrypted
    # xmlns='urn:xmpp:pte:0' by='<account>' type='https://ns.another.im/sealed/1'> around
    # the <sealed/> envelope, sealed to this device and every own device an
    # item is sealed to and signed by this device's OMEMO identity, stamped
    # $ts (microseconds), with {$node $itemId} as its context so it opens only
    # there; "" when there is no OMEMO identity to seal with (logged once a
    # connection, by the caller's name $what).
    method sealFor {what node itemId ts text {recipients usable}} {
        set sealed [$self seal $node $itemId $ts $text $recipients]
        if {$sealed eq "" && !$NoSealLogged} {
            set NoSealLogged 1
            jlog inform "pte_seal: $what stay on this device: no OMEMO identity to seal them with"
        }
        return $sealed
    }

    # sealFor without the word: "" for no identity, the caller says why.
    # $rule `compared` seals to this device and the own devices whose codes
    # were compared alone (SealRecipients).
    method seal {node itemId ts text {rule usable}} {
        set recipients [$self SealRecipients $rule]
        if {![llength $recipients]} { return "" }
        set h [$self OmemoHandle]
        return [::xmpp::client::pte::wrap [jid bare [$h account_jid]] $NS_SEALED1 \
            [::xmpp::client::pte_seal::seal [list $node $itemId] $ts $text $recipients $h $NS_SEALED1]]
    }

    # The <sealed/> inside a PTE element of one of our nodes, once the
    # wrapper is well formed, says it was published by this account (`by`,
    # whatever the server put in the event's from) and names our mechanism;
    # an error with one fixed reason otherwise (errorcode {TACKY_PTE_SEAL
    # REFUSED}). A mechanism this node is not read under -- an OMEMO 2
    # item, which a device can open only once -- is refused the same way.
    method pteEnvelope {encNode} {
        if {[catch {::xmpp::client::pte::unwrap $encNode} w]} {
            Refused "malformed PTE element: $w"
        }
        set me [$client bare]
        if {[catch {jid norm [dict get $w by]} by] || $by ne $me} {
            Refused "published by another account"
        }
        if {[dict get $w type] ne $NS_SEALED1} {
            Refused "encrypted with a mechanism this node is not read under"
        }
        set inner [dict get $w inner]
        if {[dict get $inner tag] ne "sealed" || [dict get $inner ns] ne $NS_SEALED1} {
            Refused "no <sealed/> of $NS_SEALED1"
        }
        return $inner
    }

    proc Refused {reason} {
        return -level 2 -code error -errorcode {TACKY_PTE_SEAL REFUSED} $reason
    }

    # {ts text}: the PTE item payload sealFor made for item $itemId of
    # $node (here or on another own device), checked (pteEnvelope),
    # verified and opened (openSealed). An error with one fixed reason
    # otherwise, never the text.
    method openPte {node itemId encNode} {
        set sealed [$self pteEnvelope $encNode]
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        return [list $ts [$self openSealed [list $node $itemId] $ts $sealed]]
    }

    # The text of a sealed envelope: a <sealed/> of a PTE item ($context
    # {node itemId}). Verified first (Verify: signed by a device of ours
    # OMEMO would encrypt to; errorcode {TACKY_PTE_SEAL REFUSED}), then opened
    # with this device's key ({TACKY_PTE_SEAL UNREADABLE}, as for no OMEMO
    # identity here). An error with one of their fixed reasons otherwise,
    # never the text.
    #
    # $signer `verified` asks more of the signer: this device, or one of
    # ours the user verified (OwnDeviceVerified; `compared`: one whose codes
    # were compared, OwnDeviceCompared; {TACKY_PTE_SEAL
    # UNVERIFIED} for one OMEMO would merely encrypt to under blind trust). For what changes OMEMO itself (trust decisions,
    # a chat's encryption): our device list is the server's to serve, and
    # under blind trust a device it adds is one OMEMO encrypts to, so that
    # alone would let the server decide them.
    method openSealed {context ts node {signer usable}} {
        set h [$self OmemoHandle]
        if {$h eq ""} {
            return -code error -errorcode {TACKY_PTE_SEAL UNREADABLE} "no OMEMO identity"
        }
        if {[catch {$self Verify $h $context $ts $node} r opts]} {
            # A device of ours whose key OMEMO has not seen yet (its bundle
            # still on the way at a connect) is not read now, as one not
            # sealed to us, rather than refused.
            if {[lindex [dict get $opts -errorcode] 1] eq "UNKNOWN"} {
                return -code error -errorcode {TACKY_PTE_SEAL UNREADABLE} $r
            }
            return -code error -errorcode {TACKY_PTE_SEAL REFUSED} $r
        }
        if {$signer ne "usable" && $r != [$h device_id] && ![OwnDeviceMeets $signer $h [$h account_jid] $r]} {
            return -code error -errorcode {TACKY_PTE_SEAL UNVERIFIED} \
                "signed by a device of ours the user has not decided to trust"
        }
        if {[catch {$self Open $h $context $ts $node} r]} {
            return -code error -errorcode {TACKY_PTE_SEAL UNREADABLE} $r
        }
        return $r
    }

    # -- the keys items are sealed to ------------------------------------

    # The omemo module, which signs and checks as this device (omemo
    # handle); "" while there is no identity (or no OMEMO).
    method OmemoHandle {} {
        if {[catch {$client omemo handle} h]} { return "" }
        return $h
    }

    # 1 when the <sealed/> SEALED holds a key for this device (the item may
    # still not open: a bad key, a bad signature), 0 when it was sealed to
    # other devices only, or there is no identity here.
    method sealedToMe {sealed} {
        set h [$self OmemoHandle]
        if {$h eq ""} { return 0 }
        set own [$h device_id]
        set found 0
        xsearch $sealed key -script keyNode {
            if {[xsearch $keyNode -get @rid] eq $own} { set found 1 }
        }
        return $found
    }

    # {priv pub}: this device's seal key, made on first use.
    method DraftKeypair {} {
        if {$KeyPair eq ""} {
            set KeyPair [::xmpp::client::keypair::ensure $client $STORE \
                drafts_private_key drafts_public_key]
        }
        return $KeyPair
    }

    # {device pub} for every device an item is sealed to now: this one, and
    # each own device whose published key carries a valid signature by the
    # identity OMEMO holds for it and that OMEMO would encrypt to. Empty
    # without an OMEMO identity. Under $rule `compared` (the sync store's
    # secret tier: the Matrix seeds with the key backup's key, the OpenPGP
    # key) only the own devices whose codes were compared (OwnDeviceCompared),
    # never one blind trust takes, which a device the server adds to our list
    # would be, nor one trusted by a bare tap before 1.4.0: those keys open
    # what was written before. With no other device compared the item stays
    # sealed to this one alone.
    method SealRecipients {{rule usable}} {
        set h [$self OmemoHandle]
        if {$h eq ""} { return {} }
        set acc [$h account_jid]
        set own [$h device_id]
        set out [list [list $own [lindex [$self DraftKeypair] 1]]]
        dict for {dev entry} $DraftKeys {
            if {$dev == $own || [$self VerifiedKey $h $dev] eq ""} continue
            if {![OwnDeviceMeets $rule $h $acc $dev]} continue
            lappend out [list $dev [dict get $entry pub]]
        }
        return $out
    }

    # The seal key our keys node holds for $dev, once its signature verifies
    # under the identity OMEMO holds for that device of ours; "" otherwise.
    method VerifiedKey {h dev} {
        if {![dict exists $DraftKeys $dev]} { return "" }
        set acc [$h account_jid]
        set entry [dict get $DraftKeys $dev]
        set msg [::xmpp::client::pte_seal::keyMessage $acc $dev [dict get $entry pub]]
        if {[catch {$h verify $acc $dev $msg [dict get $entry sig]} verdict]
                || $verdict ne "ok"} { return "" }
        return [dict get $entry pub]
    }


    # Whether OMEMO would encrypt to $dev, a device of ours: trusted, or
    # undecided under blind trust as OMEMO applies it, only while no device
    # of ours has been verified.
    proc OwnDeviceTrusted {h acc dev} {
        switch -- [$h trustOf $acc $dev] {
            trusted { return 1 }
            undecided - "" { return [expr {[$h blind_trust] && ![OwnVerified $h $acc]}] }
        }
        return 0
    }

    # Whether $dev, a device of ours, is one the user verified. For the
    # account's own devices "trusted" and "verified" are one thing (the
    # owner's rulings of 2026-12-12, since 1.4.0): the row's trust is
    # `trusted`, under the key it holds now. Since 1.4.0 only a comparison
    # writes that for an own device -- the verify window (emoji, the
    # fingerprints, its code), a scanned trust URI, a device link, a
    # verification synced from a device of ours that counts (omemo-trust/0
    # non-blind, XEP-0450), the Matrix SAS or cross-signing, a backup or a
    # Conversations VERIFIED import; the host's omemo trust and
    # accept_identity refuse one (OWN_VERIFY). An own device trusted by a
    # bare tap before 1.4.0 (blind or not) still counts; taking its trust
    # back ends that. The blind-trust setting leaves a row undecided and
    # never counts (OwnDeviceTrusted is that rule). Before 1.4.0 this was
    # trust_list's `verified` (a compared key or a link).
    proc OwnDeviceVerified {h acc dev} {
        expr {[$h trustOf $acc $dev] eq "trusted"}
    }

    # Whether $dev, a device of ours, is one whose codes were compared for
    # certain (omemo OwnCompared): not one that may have been trusted by a
    # bare tap before 1.4.0. The rule of the secret tier, as of the keys of
    # older Megolm messages (megolm-0.md 8.4), which its entries lead to.
    proc OwnDeviceCompared {h acc dev} { $h OwnCompared $dev }

    # Whether $dev, a device of ours, meets the rule a node names for its
    # signer or its recipients.
    proc OwnDeviceMeets {rule h acc dev} {
        switch -- $rule {
            usable { OwnDeviceTrusted $h $acc $dev }
            verified { OwnDeviceVerified $h $acc $dev }
            compared { OwnDeviceCompared $h $acc $dev }
            default { error "pte_seal: no rule $rule" }
        }
    }

    # Whether the user verified a device of ours with a compared key or a
    # link (trust_list's `verified`), not blind trust, which OMEMO's
    # AnyVerified skips too: what ends blind trust for our own devices.
    proc OwnVerified {h acc} {
        $h HasVerified $acc
    }

    # The device of ours that signed a sealed envelope, once its signature
    # verifies under the identity OMEMO holds for that device and OMEMO
    # would encrypt to it (this device, or OwnDeviceTrusted); an error
    # naming one fixed reason otherwise, never the text.
    method Verify {h context ts node} {
        set acc [$h account_jid]
        lassign [::xmpp::client::pte_seal::signature $acc $context $ts $node] dev msg sig
        if {![catch {$h verify $acc $dev $msg $sig} verdict] && $verdict eq "unknown"
                && [$h mayBeOwn $dev]} {
            return -code error -errorcode {TACKY_PTE_SEAL UNKNOWN} \
                "signed by a device of ours whose key is not known here yet"
        }
        if {[catch {$h verify $acc $dev $msg $sig} verdict]
                || $verdict ne "ok"} {
            error "the signature does not verify under a device of ours"
        }
        if {$dev != [$h device_id] && ![OwnDeviceTrusted $h $acc $dev]} {
            error "signed by a device of ours that is not trusted"
        }
        return $dev
    }

    # The text of a sealed envelope, opened with this device's key; an error
    # when there is no key for this device or the item does not open.
    method Open {h context ts node} {
        ::xmpp::client::pte_seal::open $context $ts $node [$h device_id] \
            [lindex [$self DraftKeypair] 0]
    }

    method OnKeysResult {stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            set DraftKeys {}
            xsearch $stanza pubsub items item -script itemNode {
                $self ApplyKeyItem $itemNode
            }
        }
        $self PublishOwnKey
        set Up 1
        $self ScheduleCheck
    }

    method OnKeysEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        set eventNode [lindex $eventNodes 0]
        if {[llength [xsearch $eventNode purge]] || [llength [xsearch $eventNode delete]]} {
            set DraftKeys {}
            return
        }
        xsearch $eventNode items item -script itemNode {
            $self ApplyKeyItem $itemNode
        }
        xsearch $eventNode items retract -script retractNode {
            dict unset DraftKeys [xsearch $retractNode -get @id]
        }
        $self ScheduleCheck
    }

    # One device's key as published; its signature is checked when an item
    # is sealed, against the identity OMEMO holds for that device then.
    method ApplyKeyItem {itemNode} {
        set id [xsearch $itemNode -get @id]
        set keyNode [lindex [xsearch $itemNode key -ns $NS_KEYS] 0]
        if {$keyNode eq "" || ![::xmpp::client::pte_seal::isDeviceId $id]
                || [xsearch $keyNode -get @device] ne $id} return
        if {[catch {
            set pub [binary decode base64 -strict [xsearch $keyNode pub -get body]]
            set sig [binary decode base64 -strict [xsearch $keyNode sig -get body]]
        }] || [string length $pub] != 32 || [string length $sig] != 64} return
        dict set DraftKeys $id [dict create pub $pub sig $sig]
    }

    # Publishes this device's seal key, signed by its OMEMO identity, unless
    # the node already holds exactly that. The items this installation
    # published under an earlier device id (an identity renewed, omemo.tcl
    # RenewIdentity) are retracted (RetireOwnKeys).
    method PublishOwnKey {args} {
        set h [$self OmemoHandle]
        if {$h eq ""} return
        if {[catch {$client pubsub pep} pep] || $pep eq "unsupported"} return
        set acc [$h account_jid]
        set dev [$h device_id]
        set pub [lindex [$self DraftKeypair] 1]
        $self RetireOwnKeys $dev
        if {[dict exists $DraftKeys $dev]} {
            set have [dict get $DraftKeys $dev]
            if {[dict get $have pub] eq $pub && [$h verify $acc $dev \
                    [::xmpp::client::pte_seal::keyMessage $acc $dev $pub] [dict get $have sig]] eq "ok"} return
        }
        set sig [$h sign [::xmpp::client::pte_seal::keyMessage $acc $dev $pub]]
        dict set DraftKeys $dev [dict create pub $pub sig $sig]
        $client pubsub publishPrivate $NS_KEYS [j item -id $dev {
            j key -ns $NS_KEYS -device $dev {
                j pub -body [binary encode base64 $pub]
                j sig -body [binary encode base64 $sig]
            }
        }] [::xmpp::client::pte_seal::privateOptions max] [mymethod OnPublishResult]
    }

    method OnPublishResult {stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [::xmpp::client::pte_seal::errorCondition $stanza]
        # No PEP, or none we may keep private: said once.
        if {$condition in {feature-not-implemented service-unavailable}} {
            if {$NoPepLogged} return
            set NoPepLogged 1
        }
        jlog inform "pte_seal: could not publish the seal key: $condition"
    }

    # The device ids this installation published a seal key under, kept in
    # the account's store. Every one but $dev, the identity's now, is an
    # identity this device no longer holds: its item is retracted, or other
    # devices would go on sealing to a key whose owner is gone. An id is
    # forgotten once the server has answered its retraction (an error too:
    # there was nothing to retract, or it never will be); a timeout leaves
    # it for the next publish.
    method OwnKeyDevices {} {
        set raw [[$client store] module_get_text [$client account_id] $STORE drafts_key_devices]
        lmap d $raw { if {![::xmpp::client::pte_seal::isDeviceId $d]} continue; set d }
    }

    method SaveOwnKeyDevices {devs} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $STORE drafts_key_devices [lsort -unique -integer $devs]]]
    }

    method RetireOwnKeys {dev} {
        set devs [$self OwnKeyDevices]
        if {$dev ni $devs} { $self SaveOwnKeyDevices [concat $devs $dev] }
        foreach old $devs {
            if {$old == $dev} continue
            dict unset DraftKeys $old
            $client iq request -type set -command [mymethod OnOwnKeyRetired $old] -payload \
                [j pubsub -ns $NS_PUBSUB {
                    j retract -node $NS_KEYS -notify true {
                        j item -id $old
                    }
                }]
        }
    }

    method OnOwnKeyRetired {old stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set cond [dict get [stanza_error $stanza] condition]
            if {$cond eq "remote-server-timeout"} return
            jlog debug "pte_seal: retracting the seal key of device $old: $cond"
        }
        set devs [$self OwnKeyDevices]
        set i [lsearch -exact $devs $old]
        if {$i < 0} return
        $self SaveOwnKeyDevices [lreplace $devs $i $i]
    }

    # -- sealing again for a new recipient ---------------------------------

    # Items on $node (at most $maxItems, as privateOptions takes it) are
    # sealed again, as they are, when an own device becomes a recipient;
    # read under $signer (openSealed's). The synced lists are declared by
    # `sync`; the sync store (sync.tcl) declares its tiers.
    method resealable {node maxItems {signer usable} {recipients usable} {current ""}} {
        dict set Resealable $node [dict create max $maxItems signer $signer recipients $recipients \
            current $current]
    }

    method OnResumed {args} {
        set Up 1
        $self ScheduleCheck
    }

    method OnDown {args} {
        set Up 0
        tacky::clock after cancel $CheckToken
        tacky::clock after cancel $ResealToken
        tacky::clock after cancel $KeysToken
        set CheckToken ""
        set ResealToken ""
        set KeysToken ""
        set KeysAsked {}
        set Pass ""
        set Again 0
    }

    method OnTrustList {args} {
        set h [$self OmemoHandle]
        if {$h eq "" || ![dict exists $args -jid]} return
        if {[jid norm [dict get $args -jid]] ne [jid norm [$h account_jid]]} return
        $self ScheduleCheck
    }

    # Several triggers in one turn are one check.
    method ScheduleCheck {args} {
        if {$CheckToken eq ""} { set CheckToken [tacky::clock after idle [mymethod CheckRecipients]] }
    }

    # Whether a device items are sealed to now was not one when the items
    # here were last made readable to every recipient (reseal_covered in the
    # module store); if so, a pass after a random delay, so that of several
    # devices of ours online one usually seals again and the rest find it
    # done. A smaller set is remembered as it is, so a device that comes
    # back is sealed to again.
    method CheckRecipients {} {
        set CheckToken ""
        if {!$Up} return
        # Keys of our own devices still to come (a sign-in's, all at once
        # after the catch-up): looked at when they are in (<SelfReady>),
        # not once for each, a pass reading every node each time.
        set h [$self OmemoHandle]
        if {$h ne "" && [$h WarmingOwn]} return
        $self AskMissingKeys
        if {$Pass ne ""} {
            set Again 1
            return
        }
        if {$ResealToken ne ""} return
        set now [$self RecipientIds]
        if {![llength $now]} return
        set covered [$self Covered]
        # The compared ones apart: a device covered already whose codes the
        # user now compares is a new recipient of the secret tier. (The name
        # it is kept under is from when verified was enough.)
        set nowV [$self RecipientIds compared]
        set coveredV [$self Covered reseal_covered_verified]
        if {![llength [lmap d $now { if {$d in $covered} continue; set d }]]
                && ![llength [lmap d $nowV { if {$d in $coveredV} continue; set d }]]} {
            if {$now ne $covered} { $self SaveCovered $now }
            if {$nowV ne $coveredV} { $self SaveCovered $nowV reseal_covered_verified }
            return
        }
        lassign $::xmpp::client::pte_seal::RESEAL_JITTER_MS lo hi
        set ResealToken [tacky::clock after [expr {$lo + int(rand() * ($hi - $lo + 1))}] [mymethod Reseal]]
    }

    # An own device OMEMO would encrypt to (its identity in, trusted) whose
    # seal key is not here: the key's PEP event never came (a loaded server,
    # 2026-11-28: a device signed in beside another never got the other's
    # key, so nothing it synced reached that device until its next
    # <Ready>), or that device had not published it yet when the node was
    # read. The keys node is read again for it, KEYS_REREAD_MS later and
    # then three and nine times that while it is still missing, at most
    # KEYS_REREADS times a connection (a client of the account that
    # publishes no seal key, another OMEMO client, costs those reads); the
    # answer is taken as the read at <Ready> is, and checked again.
    method AskMissingKeys {} {
        set h [$self OmemoHandle]
        if {$h eq "" || $KeysToken ne ""} return
        set acc [$h account_jid]
        set own [$h device_id]
        set tries -1
        foreach row [$h trust_list -jid $acc] {
            set dev [dict get $row device]
            if {$dev == $own || [dict exists $DraftKeys $dev]} continue
            if {[dict getdef $row fingerprint ""] eq "" || ![OwnDeviceTrusted $h $acc $dev]} continue
            set n [dict getdef $KeysAsked $dev 0]
            if {$n >= $::xmpp::client::pte_seal::KEYS_REREADS} continue
            if {$tries < 0 || $n < $tries} { set tries $n }
        }
        if {$tries < 0} return
        # Every missing device counts this read.
        foreach row [$h trust_list -jid $acc] {
            set dev [dict get $row device]
            if {$dev == $own || [dict exists $DraftKeys $dev]} continue
            if {[dict getdef $row fingerprint ""] eq "" || ![OwnDeviceTrusted $h $acc $dev]} continue
            dict incr KeysAsked $dev
        }
        set ms [expr {$::xmpp::client::pte_seal::KEYS_REREAD_MS * 3 ** $tries}]
        set KeysToken [tacky::clock after $ms [mymethod RereadKeys]]
    }

    method RereadKeys {} {
        set KeysToken ""
        if {!$Up} return
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS_KEYS
        }] -command [mymethod OnKeysResult]
    }

    method RecipientIds {{rule usable}} {
        lsort -integer -unique [lmap r [$self SealRecipients $rule] { lindex $r 0 }]
    }

    method Covered {{key reseal_covered}} {
        set raw [[$client store] module_get_text [$client account_id] $STORE $key]
        lmap d $raw { if {![::xmpp::client::pte_seal::isDeviceId $d]} continue; set d }
    }

    method SaveCovered {devs {key reseal_covered}} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $STORE $key $devs]]
    }

    # Every resealable node is read, and each item this device can open
    # that lacks a key for one of today's recipients is sealed again: the
    # same text, the same stamp (so no device takes it for a newer change),
    # to those recipients and to the devices it was sealed to already (whose
    # keys still verify: they had it, and a device of ours that disagrees
    # about one of them does not seal it away again), signed by this device.
    # An item that already has every recipient's key, because another device
    # of ours got there first, stays as it is.
    method Reseal {} {
        set ResealToken ""
        if {!$Up || ![llength $Resealable]} return
        set target [$self RecipientIds]
        if {![llength $target]} return
        if {[catch {$client pubsub pep} pep] || $pep eq "unsupported"} return
        set serial [incr PassSerial]
        set Pass [dict create serial $serial target $target targetV [$self RecipientIds compared] \
            pending [dict size $Resealable] ok 1 count 0]
        dict for {node spec} $Resealable {
            $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                j items -node $node
            }] -command [mymethod OnResealItems $serial $node $spec]
        }
    }

    method OnResealItems {serial node spec stanza} {
        if {$Pass eq "" || [dict get $Pass serial] != $serial} return
        if {[xsearch $stanza -get @type] eq "error"} {
            # A node never published holds nothing to seal again.
            if {[::xmpp::client::pte_seal::errorCondition $stanza] ne "item-not-found"} {
                dict set Pass ok 0
            }
        } else {
            xsearch $stanza pubsub items item -script itemNode {
                if {[$self ResealItem $node $spec $itemNode [dict get $Pass target] [dict get $Pass targetV]]} {
                    dict incr Pass count
                }
            }
        }
        dict incr Pass pending -1
        if {[dict get $Pass pending] > 0} return
        set done $Pass
        set Pass ""
        if {[dict get $done count]} {
            jlog inform "pte_seal: [dict get $done count] synced item(s) sealed again for the devices of ours\
                [join [dict get $done target] {, }]"
        }
        # A node that could not be read is tried again at the next check.
        if {[dict get $done ok]} {
            $self SaveCovered [dict get $done target]
            $self SaveCovered [dict get $done targetV] reseal_covered_verified
        }
        if {$Again} {
            set Again 0
            $self ScheduleCheck
        }
    }

    # 1 when the item went up sealed again.
    method ResealItem {node spec itemNode target {targetV {}}} {
        set rule [dict getdef $spec recipients usable]
        if {$rule eq "compared"} { set target $targetV }
        set id [xsearch $itemNode -get @id]
        set enc [::xmpp::client::pte::find $itemNode]
        if {$id eq "" || $enc eq "" || [catch {$self pteEnvelope $enc} sealed]} { return 0 }
        set have {}
        xsearch $sealed key -script keyNode { lappend have [xsearch $keyNode -get @rid] }
        if {![llength [lmap d $target { if {$d in $have} continue; set d }]]} { return 0 }
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        if {$ts <= 0} { return 0 }
        # Nor one stamped too far ahead, which no list here takes (Apply).
        if {[::xmpp::client::pte_seal::tooFar $ts]} { return 0 }
        # What this device would not take from the node, it does not vouch for.
        if {[catch {$self openSealed [list $node $id] $ts $sealed [dict get $spec signer]} text]} {
            return 0
        }
        # The owner's word: what it no longer holds as current (cleared,
        # or newer here) does not go up again.
        set current [dict getdef $spec current ""]
        if {$current ne "" && ![{*}$current check $id $ts $text $itemNode]} { return 0 }
        set h [$self OmemoHandle]
        set acc [$h account_jid]
        set recipients [$self SealRecipients $rule]
        set ids [lmap r $recipients { lindex $r 0 }]
        foreach dev [lsort -unique $have] {
            if {$dev in $ids || [$h trustOf $acc $dev] in {untrusted compromised}} continue
            if {$rule eq "compared" && ![OwnDeviceCompared $h $acc $dev]} continue
            set pub [$self VerifiedKey $h $dev]
            if {$pub ne ""} { lappend recipients [list $dev $pub] }
        }
        set item [::xmpp::client::pte::wrap [jid bare $acc] $NS_SEALED1 \
            [::xmpp::client::pte_seal::seal [list $node $id] $ts $text $recipients $h $NS_SEALED1]]
        $client pubsub publishPrivate $node [j item -id $id { j #as-is $item }] \
            [::xmpp::client::pte_seal::privateOptions [dict get $spec max]] \
            [mymethod OnResealPublished $node $current $id $ts]
        return 1
    }

    method OnResealPublished {node current id ts stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            if {$current ne ""} { {*}$current sealed $id $ts }
            return
        }
        jlog inform "pte_seal: an item of $node could not be sealed again:\
            [::xmpp::client::pte_seal::errorCondition $stanza]"
    }
}

# tacky_pte_list - one list of the account kept in step with its other
# devices through a private node of ours (`pte_seal sync`): one item, id
# `current`, the whole list each time, sealed (pte_seal sealFor) and stamped
# with the list's own stamp in microseconds.
#
# The node is read on <Ready>. An item is refused -- logged with a fixed
# reason, never its content, and changing nothing -- when it is not sealed,
# not by this account, not stamped, not signed by a device of ours (by one
# the user verified, for -signer verified), or no list of the owner's
# (-apply's error). One no newer than the list here (-stamp) is ignored; a
# newer one that opens here is the owner's to apply (-apply), which publishes
# nothing back. The newest stamp the node showed this connection is kept
# (nodeTs): an item ignored as older, applied, or sealed but not to this
# device (it got its identity later) counts, a refused one does not. After
# the read, the list here goes up when it is ahead of the node (-ahead; by
# default its stamp newer than nodeTs): the node held nothing, something
# older, or nothing readable. A PEP event is read the same way, and publishes
# nothing unless the list merges (-merge). A node whose item was not read for
# want of something about our own devices (not sealed to this device, its
# signer's key not in yet, its signer not verified for -signer verified) is
# read again when those change (omemo <TrustList> for our JID). pte_seal seals
# the item again for an own device that joins later; that copy comes as the
# node's event, and since an event can be missed, a read that found the item
# sealed to other devices of ours only fetches the node again after
# REFETCH_MS (10 s, 30 s, 2 and 10 min, once each a connection, until a read
# opens it).
#
# A list of a feature the account may never use (-lazy) is read at <Ready>
# only when its owner says the account uses it, else at the owner's `want`
# (the feature seen, say a gateway that speaks it), once a session: an
# account without it asks nothing of a node that does not exist. A
# `publish` before that read asks for it, and the read publishes when the
# list here is ahead; a PEP event of the node is read whatever the state.
#
# A change here is published by the owner (`publish`) once the session is
# ready; one made while it is not waits for the next <Ready>, whose read then
# finds the node behind. An identity made after the read publishes what could
# not be sealed then. A device without an OMEMO identity publishes nothing
# (pte_seal says so once a connection); a server without PEP or
# publish-options is told of once a connection.
#
# Options, each command called with the arguments shown appended:
#   -node NS          the node, and the list's namespace
#   -what WORDS       what the list holds, plural ("pinned chats")
#   -list WORDS       the list itself in a log line ("a pinned chats list")
#   -signer usable|verified|compared   the signer openSealed asks for
#   -recipients usable|compared  who the item is sealed to: every own device
#                             OMEMO would encrypt to (usable), or only those
#                             whose codes were compared (SealRecipients)
#   -stamp CMD        -> the list's stamp here, 0 for none
#   -snapshot CMD     -> {ts xml} to publish; nothing for a ts of 0
#   -apply CMD ts xml from -> the owner applies a newer list ($from this
#                     object, for an owner that passes it on to its other
#                     nodes); an error for one that is no list of its
#   -merge 0|1        1: -apply answers whether the list here has something
#                     the node's lacks, and it goes up again if so
#   -older 0|1        1: an item older than the list here is opened and
#                     given to -apply too (which merges it), not ignored;
#                     one stamped as the list here still is
#   -ahead CMD nodeTs -> 1 when the list here should go up after a read
#   -published CMD ts after a list sealed at $ts went to the node
#   -lazy CMD         -> 1 when the node is read at <Ready>; "" (the
#                     default) reads it at every <Ready>, else only then or
#                     at `want`
#   -settled CMD      once a session's list here is in step with the node:
#                     its read answered (and applied), or the stream resumed.
#                     `settling` answers 1 until then while a session is up
#                     or coming up (a -lazy list not asked for: 0)
#   -legacy 0|1       1: an old node read once to move its list into the
#                     sync store (sync.tcl's header, docs/protocol/sync-0.md
#                     section 7.5). Read under the same -signer, -stamp and
#                     -apply rules, but only at `want` (the next <Ready>'s
#                     when no session is up), once a session; never
#                     published (publish does nothing, nor does a read or a
#                     merge put anything up), no +notify in caps, no PEP
#                     events, not sealed again. -settled is called once that
#                     read is answered (applied, refused, empty or
#                     item-not-found), never on a resume, and never for a
#                     read that failed (a timeout, the stream gone, any
#                     other error): it said nothing of the node, and an
#                     owner moves its list on -settled (sync-0.md 7.5)
#   -unread CMD       a -legacy list's read that failed: called in place of
#                     -settled; the next want reads the node again

tacky::type tacky_pte_list {
    option -client -readonly yes
    option -node -readonly yes
    option -what -readonly yes
    option -list -readonly yes
    option -signer -readonly yes -default usable
    option -recipients -readonly yes -default usable
    option -stamp -readonly yes
    option -snapshot -readonly yes
    option -apply -readonly yes
    option -merge -readonly yes -default 0
    option -older -readonly yes -default 0
    option -ahead -readonly yes -default ""
    option -published -readonly yes -default ""
    option -lazy -readonly yes -default ""
    option -settled -readonly yes -default ""
    option -unread -readonly yes -default ""
    option -legacy -readonly yes -default 0

    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable ITEM current

    variable client
    variable node
    # 1 while the session is up and the node has been asked for.
    variable Ready 0
    # 1 while the session is up; and 1 once the node was asked for in it.
    variable Live 0
    variable Asked 0
    # The newest stamp the node was seen to hold this connection; 0 for none.
    variable NodeTs 0
    # 1 once this connection logged that the server keeps nothing private.
    variable NoPepLogged 0
    # 1 when an item of the node was not read this connection for want of
    # something about our own devices (not sealed to this device, its signer's
    # key not in yet, its signer not verified): read again when those change.
    variable Unread 0
    # The item the last read or event could not open (UNREADABLE,
    # UNVERIFIED): opened again here when our devices change, in place of
    # a second fetch of the same bytes (Reread).
    variable Kept ""
    # The pending re-read (after idle); "" for none.
    variable RereadToken ""
    # An item not sealed to this device at all (no key for it): the bytes
    # kept can never open, only a copy another device of ours seals again
    # for us can (pte_seal Reseal), which comes as the node's event. That
    # event can be missed (MG-DV 2026-11-27: a second device linked to the
    # first never heard of the seeds' resealed copy and stayed without
    # them), so the node is fetched again REFETCH_MS after such a read, a
    # few times a connection while it stays so; the timer and the attempts
    # made this connection.
    variable RefetchToken ""
    variable Refetches 0
    # A legacy list's want made while no session was up: read at the next.
    variable WantPending 0
    # 1 when the item Apply had last was a list opened here, or one no newer
    # than ours (OnResult).
    variable Took 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set node $options(-node)
        if {!$options(-legacy)} {
            $client pubsub handler $node -own-only [mymethod OnEvent]
            $client caps addFeature $node+notify
        }
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
        $client bus subscribe $self omemo:<IdentityReady> [mymethod OnIdentity]
        $client bus subscribe $self omemo:<TrustList> [mymethod OnTrustList]
    }

    destructor {
        tacky::clock after cancel $RereadToken
        tacky::clock after cancel $RefetchToken
        if {!$options(-legacy)} { catch {$client pubsub unhandler $node} }
        catch {$client bus unsubscribe $self}
    }

    method nodeTs {} { return $NodeTs }

    # Whether a session is up or coming up whose read of the node is not
    # answered yet (-settled not called for it).
    method settling {} {
        if {$Ready} { return 0 }
        if {$options(-legacy)} { return [expr {$Live && $Asked}] }
        if {$Live} { return [expr {$Asked || $options(-lazy) eq ""}] }
        if {$options(-lazy) ne ""} { return 0 }
        expr {[$client conn state] in {connecting authenticating binding connected}}
    }

    method Settled {} {
        if {$options(-settled) ne ""} { {*}$options(-settled) }
    }

    # -- the session --------------------------------------------------------

    method OnReady {args} {
        set NoPepLogged 0
        tacky::clock after cancel $RefetchToken
        set RefetchToken ""
        set Refetches 0
        set Ready 0
        set NodeTs 0
        set Live 1
        set Asked 0
        if {$options(-legacy)} {
            # Read only when asked for (want): now, if it was asked while
            # no session was up.
            if {$WantPending} { $self want }
            return
        }
        if {$options(-lazy) ne "" && ![{*}$options(-lazy)]} return
        # Nor an anonymous account's lists.
        if {![catch {$client anonymous} anon] && $anon} return
        $self Read
    }

    # A -lazy list's node, read now if this session has not asked for it.
    method want {} {
        if {$options(-legacy)} {
            if {!$Live} {
                set WantPending 1
                return
            }
            if {$Asked} return
            set WantPending 0
            if {![catch {$client anonymous} anon] && $anon} {
                set Asked 1
                $self Settled
                return
            }
        }
        if {$Live && !$Asked} { $self Read }
    }

    method Read {} {
        set RereadToken ""
        set Unread 0
        set Kept ""
        set Asked 1
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $node
        }] -command [mymethod OnResult]
    }

    # Our own devices changed (a key in, a device verified): an item not
    # read for their sake is opened again, once however many changes come
    # in one turn, and applies if it is still the newer. The item kept from
    # the read is opened here rather than fetched again: the server holds
    # the same bytes (a newer item comes as the node's event, OnEvent).
    method OnTrustList {args} {
        if {!$Ready || !$Unread || $RereadToken ne "" || ![dict exists $args -jid]} return
        if {[jid norm [dict get $args -jid]] ne [$client bare]} return
        set RereadToken [tacky::clock after idle [mymethod Reread]]
    }

    # The kept item opened again; a read when there is none to open.
    method Reread {} {
        set RereadToken ""
        if {$Kept eq ""} {
            $self Read
            return
        }
        set item $Kept
        set Kept ""
        set Unread 0
        if {[$self Apply $item] || [$self Ahead]} { $self publish }
    }

    # A resumed stream kept the node's events; the list here is what it was
    # (a -lazy list's node not asked for yet still waits for its `want`).
    method OnResumed {args} {
        set Live 1
        if {$options(-legacy)} {
            if {$WantPending} { $self want }
            return
        }
        if {$Asked || $options(-lazy) eq ""} {
            set Ready 1
            $self Settled
        }
    }

    method OnDown {args} {
        set Ready 0
        set Live 0
        tacky::clock after cancel $RefetchToken
        set RefetchToken ""
    }

    # The node fetched again a while after a read found its item sealed
    # to other devices of ours only (Apply); nothing once a read opened it.
    method ScheduleRefetch {} {
        if {$RefetchToken ne ""} return
        set delays $::xmpp::client::pte_seal::REFETCH_MS
        if {$Refetches >= [llength $delays]} return
        set RefetchToken [tacky::clock after [lindex $delays $Refetches] [mymethod Refetch]]
        incr Refetches
    }

    # A read that failed, made again (OnResult): the same delays and
    # attempts a connection as a refetch.
    method ScheduleRetry {} {
        if {$RefetchToken ne ""} return
        set delays $::xmpp::client::pte_seal::REFETCH_MS
        if {$Refetches >= [llength $delays]} return
        set RefetchToken [tacky::clock after [lindex $delays $Refetches] [mymethod RetryRead]]
        incr Refetches
    }

    method RetryRead {} {
        set RefetchToken ""
        if {!$Live || $Ready || $Asked} return
        $self Read
    }

    method Refetch {} {
        set RefetchToken ""
        if {!$Ready || !$Unread} return
        $self Read
    }

    # An identity made after the read: the list could not be sealed then.
    method OnIdentity {args} {
        if {$Ready && [$self Ahead]} { $self publish }
    }

    method OnResult {stanza} {
        # A read that failed (a timeout, an error other than item-not-found)
        # says nothing of the node: taken for an empty one, the list here
        # would go up over whatever the node holds, and an owner would act
        # on a list it never saw (FR13 C2: the Matrix seeds made anew). The
        # node is read again REFETCH_MS later; nothing goes up meanwhile,
        # and the waiters (-settled) are not held for it.
        if {[xsearch $stanza -get @type] eq "error"
                && [::xmpp::client::pte_seal::errorCondition $stanza] ne "item-not-found"} {
            jlog inform "pte_seal: the $options(-what) were not read:\
                [::xmpp::client::pte_seal::errorCondition $stanza]"
            set Asked 0
            # A legacy read is the owner's to ask again (a later want), and
            # not one to move on: -unread, never -settled.
            if {$options(-legacy)} {
                if {$options(-unread) ne ""} { {*}$options(-unread) }
                return
            }
            $self ScheduleRetry
            $self Settled
            return
        }
        set Ready 1
        set behind 0
        set took 1
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                if {[$self Apply $itemNode]} { set behind 1 }
                if {!$Took} { set took 0 }
            }
        }
        # An old node may go only once a device read it (sync.tcl).
        if {$options(-legacy)} { catch {$client sync old_read $node $took} }
        if {$behind || [$self Ahead]} { $self publish }
        $self Settled
    }

    method Ahead {} {
        if {$options(-ahead) ne ""} { return [{*}$options(-ahead) $NodeTs] }
        return [expr {[{*}$options(-stamp)] > $NodeTs}]
    }

    method OnEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        # A purged or deleted node holds no list; ours stays and goes back
        # up with the next change.
        set behind 0
        xsearch [lindex $eventNodes 0] items item -script itemNode {
            if {[$self Apply $itemNode]} { set behind 1 }
        }
        if {$behind} { $self publish }
    }

    # The item applied when it is a newer list than ours that opens here; 1
    # when a merging list should go up again, 0 otherwise.
    method Apply {itemNode} {
        set Took 0
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} {
            $self Refused "not sealed"
            return 0
        }
        if {[catch {$client pte_seal pteEnvelope $enc} sealed]} {
            $self Refused $sealed
            return 0
        }
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        if {![string is entier -strict $ts] || $ts <= 0} {
            $self Refused "no stamp"
            return 0
        }
        # Stamped too far ahead: refused, and the stamp not seen (since
        # 1.4.0), so it freezes no list and a list here still goes up
        # over it after a read (Ahead).
        if {[::xmpp::client::pte_seal::tooFar $ts]} {
            $self Refused "stamped too far ahead"
            return 0
        }
        set here [{*}$options(-stamp)]
        if {$ts == $here || ($ts < $here && !$options(-older))} {
            # Logged, as every other drop is.
            if {$ts < $here} {
                jlog debug "pte_seal: $options(-list) on the server is older than the one here (stamp $ts), not applied"
            } else {
                jlog debug "pte_seal: $options(-list) on the server is the one here (stamp $ts), not applied again"
            }
            $self SawStamp $ts
            set Took 1
            return 0
        }
        set context [list $node [xsearch $itemNode -get @id]]
        if {[catch {$client pte_seal openSealed $context $ts $sealed $options(-signer)} xml opts]} {
            # One of pte_seal's fixed reasons, never the list.
            switch -- [lindex [dict get $opts -errorcode] 1] {
                UNREADABLE {
                    jlog debug "pte_seal: $options(-list) on the server is not readable here: $xml"
                    $self SawStamp $ts
                    set Unread 1
                    set Kept $itemNode
                    if {![$client pte_seal sealedToMe $sealed] && !$options(-legacy)} { $self ScheduleRefetch }
                }
                UNVERIFIED {
                    # What changes OMEMO itself comes only from a device the
                    # user verified; read again once one is (OnTrustList).
                    # The node holds a newer list all the same: ours does not
                    # go up over it at every connect (Ahead), which the
                    # devices that can read it would miss.
                    jlog debug "pte_seal: $options(-list) on the server was ignored: $xml"
                    $self SawStamp $ts
                    set Unread 1
                    set Kept $itemNode
                }
                default { $self Refused $xml }
            }
            return 0
        }
        # An -older item older than one the node was seen to hold since (our
        # own publish's late echo, say) is merged, but nothing goes up for it.
        set stale [expr {$options(-older) && $ts < $NodeTs}]
        if {[catch {{*}$options(-apply) $ts $xml $self} behind]} {
            jlog inform "pte_seal: $options(-list) on the server was not read: $behind"
            return 0
        }
        $self SawStamp $ts
        set Took 1
        return [expr {$options(-merge) && $behind && !$stale}]
    }

    method Refused {reason} {
        jlog inform "pte_seal: $options(-list) on the server was refused: $reason"
    }

    method SawStamp {ts} {
        if {$ts > $NodeTs} { set NodeTs $ts }
    }

    # -- publishing ---------------------------------------------------------

    # The list here to the node, sealed; nothing while the session is down
    # (the next <Ready> catches up), before it has a stamp, or without an
    # identity to seal with. A -lazy list not read yet this session is read
    # first, and goes up from there when it is ahead.
    method publish {} {
        if {$options(-legacy)} return
        if {!$Ready} {
            $self want
            return
        }
        lassign [{*}$options(-snapshot)] ts xml
        if {![string is entier -strict $ts] || $ts <= 0} return
        set sealed [$client pte_seal sealFor $options(-what) $node $ITEM $ts $xml $options(-recipients)]
        if {$sealed eq ""} return
        $self SawStamp $ts
        if {$options(-published) ne ""} { {*}$options(-published) $ts }
        $client pubsub publishPrivate $node [j item -id $ITEM { j #as-is $sealed }] \
            [::xmpp::client::pte_seal::privateOptions 1] [mymethod OnPublishResult]
    }

    method OnPublishResult {stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [::xmpp::client::pte_seal::errorCondition $stanza]
        if {$condition in {feature-not-implemented service-unavailable}} {
            if {$NoPepLogged} return
            set NoPepLogged 1
        }
        jlog inform "pte_seal: could not publish the $options(-what): $condition"
    }
}

# The cipher, apart from the module so a test can play another device of the
# account with it. One envelope: https://ns.another.im/sealed/1's <sealed/>,
# the PTE mechanism (pte.tcl), the context {node itemId}, so an item opens
# only in the node and under the id it was sealed for. The namespace leads
# the associated data, the signed message and the key label. The first
# envelope, a <draft/> of https://ns.another.im/drafts/1 over a chat JID, is
# refused since 1.4.0 as any other element (kindOf).
namespace eval ::xmpp::client::pte_seal {
    variable NS_SEALED1 https://ns.another.im/sealed/1
    # A list's stamp is believed up to AHEAD_US past now (half the sync
    # store's GC_SKEW_US, as its clock follows: docs/protocol/sync-0.md
    # section 4); since 1.4.0.
    variable AHEAD_US [expr {43200 * 1000000}]
    variable NS_KEYS https://ns.another.im/drafts-keys/0
    variable LABEL1 "https://ns.another.im/sealed/1 key"
    # The random delay, in milliseconds, before the items are sealed again
    # for a new recipient: {least most}. A test sets {0 0}.
    variable RESEAL_JITTER_MS {500 5000}
    # The delay, in milliseconds, before the keys node is read again for an
    # own device whose seal key is missing (AskMissingKeys). A test sets 0.
    variable KEYS_REREAD_MS 5000
    variable KEYS_REREADS 3
    # The delays, in milliseconds, of a synced list's fetches again after a
    # read found its item sealed to other devices of ours only (tacky_pte_list
    # ScheduleRefetch): one a connection each. A test sets them short.
    variable REFETCH_MS {10000 30000 120000 600000}
}

# The publish-options every private node carries (XEP-0223), $maxItems
# items. pubsub publishPrivate sends them, refuses a server that cannot keep
# a node private, and configures a node that exists otherwise instead of
# publishing it bare.
proc ::xmpp::client::pte_seal::privateOptions {maxItems} {
    return [list pubsub#persist_items true pubsub#max_items $maxItems \
        pubsub#send_last_published_item never pubsub#access_model whitelist]
}

# The defined condition of an error answer, `unknown` for none: the
# <error/> child that is not <text/> (stanza_error), since ejabberd writes
# the <text/> first.
proc ::xmpp::client::pte_seal::errorCondition {stanza} {
    return [dict get [stanza_error $stanza] condition]
}

# What a device's OMEMO identity signs to vouch for its seal key.
proc ::xmpp::client::pte_seal::keyMessage {acc dev pub} {
    variable NS_KEYS
    return [binary format a*ca*cIa* $NS_KEYS 0 [encoding convertto utf-8 $acc] 0 $dev $pub]
}

# The envelope namespace of a sealed node, or an error for any other node.
proc ::xmpp::client::pte_seal::kindOf {node} {
    variable NS_SEALED1
    set ns [if {[dict exists $node ns]} {dict get $node ns}]
    if {$ns ne $NS_SEALED1} { error "not a sealed envelope" }
    return $ns
}

# The context as the associated data and the signature carry it: the node
# namespace, 0x00, the item id.
proc ::xmpp::client::pte_seal::contextBytes {ns context} {
    if {[llength $context] != 2} { error "the context is {node itemId}" }
    lassign $context node id
    return [binary format a*ca* [encoding convertto utf-8 $node] 0 [encoding convertto utf-8 $id]]
}

proc ::xmpp::client::pte_seal::label {ns} {
    variable LABEL1
    return $LABEL1
}

proc ::xmpp::client::pte_seal::aad {context ts {ns ""}} {
    variable NS_SEALED1
    if {$ns eq ""} { set ns $NS_SEALED1 }
    return [binary format a*ca*ca* $ns 0 [contextBytes $ns $context] 0 $ts]
}

# What the publishing device's OMEMO identity signs over a sealed envelope:
# the account, the device, the context and the stamp, then every byte the
# item carries (the IV, the ciphertext, each recipient's id and sealed key
# in order), each variable part with its length in front so no two inputs
# read the same. $keys: {rid wrapped} per <key/>, raw bytes.
proc ::xmpp::client::pte_seal::sigMessage {acc dev context ts iv ct keys {ns ""}} {
    variable NS_SEALED1
    if {$ns eq ""} { set ns $NS_SEALED1 }
    set parts [list \
        [binary format a*ca*cIa*ca*c $ns 0 [encoding convertto utf-8 $acc] 0 $dev \
            [contextBytes $ns $context] 0 $ts 0] \
        [binary format Ia*Ia*I [string length $iv] $iv [string length $ct] $ct [llength $keys]]]
    foreach k $keys {
        lassign $k rid wrapped
        lappend parts [binary format IIa* $rid [string length $wrapped] $wrapped]
    }
    return [binary format [string repeat a* [llength $parts]] {*}$parts]
}

# A device id as the keys and sig elements carry it.
proc ::xmpp::client::pte_seal::isDeviceId {id} {
    expr {[regexp {^[1-9][0-9]{0,9}$} $id] && $id <= 0x7fffffff}
}

# 1 when stamp $ts (microseconds) is more than AHEAD_US past now: a device
# whose clock was that far ahead, or one that lies, made it.
proc ::xmpp::client::pte_seal::tooFar {ts} {
    variable AHEAD_US
    expr {$ts > [tacky::clock microseconds] + $AHEAD_US}
}

# $ts, or 1 when it is too far ahead (tooFar): what an owner keeps as a
# list's or record's stamp here, its floor against newer ones. A stamp kept
# before 1.4.0 bounded them (a device whose sync store clock an entry moved
# years ahead on 1.4.0-rc4) would make every real list or store entry after
# it read as older; healed it only lowers the floor (1 still says "held"),
# so the value here is kept until a real one comes, never made to look
# newer, and nothing is published for it.
proc ::xmpp::client::pte_seal::healed {ts} {
    expr {[tooFar $ts] ? 1 : $ts}
}

# The microsecond stamp a sealed envelope carries (ts, whole seconds in
# RFC 3339, and usec), 0 when it has none.
proc ::xmpp::client::pte_seal::stampOf {node} {
    set stamp [xsearch $node -get @ts]
    if {$stamp eq "" || [catch {
        clock scan $stamp -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1
    } secs]} { return 0 }
    set ts [expr {$secs * 1000000}]
    set usec [xsearch $node -get @usec]
    if {[regexp {^[0-9]{1,6}$} $usec]} { incr ts [scan $usec %d] }
    return $ts
}

# The envelope for $text under $context, stamped $ts (microseconds), sealed
# to each {device pub} of $recipients and signed by the OMEMO identity
# of $h, the publishing device (the omemo module, or a test's peer: what
# answers account_jid, device_id and sign): a <sealed/> of
# https://ns.another.im/sealed/1 ($ns, the only one there is, may name it).
proc ::xmpp::client::pte_seal::seal {context ts text recipients h {ns ""}} {
    variable NS_SEALED1
    if {$ns eq ""} { set ns $NS_SEALED1 }
    set label [label $ns]
    set key [tacky::crypto::random 32]
    set iv [tacky::crypto::random 12]
    set ct [tacky::crypto::aead_seal $key $iv [aad $context $ts $ns] [encoding convertto utf-8 $text]]
    set wrapped {}
    foreach r $recipients {
        lassign $r dev pub
        lappend wrapped [list $dev [tacky::crypto::box_seal $label $pub $key]]
    }
    set acc [$h account_jid]
    set dev [$h device_id]
    set sig [$h sign [sigMessage $acc $dev $context $ts $iv $ct $wrapped $ns]]
    return [j sealed -ns $ns -ts [clock format [expr {$ts / 1000000}] \
            -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1] -usec [expr {$ts % 1000000}] {
        j payload -iv [binary encode base64 $iv] -body [binary encode base64 $ct]
        foreach k $wrapped {
            lassign $k rid w
            j key -rid $rid -body [binary encode base64 $w]
        }
        j sig -by $dev -body [binary encode base64 $sig]
    }]
}

# {dev message sig}: the device a sealed envelope for $context at $ts says
# signed it, what that signature must be over (sigMessage, rebuilt from
# the item as it arrived) and the signature's 64 bytes; an error, one of
# a few fixed reasons, when the item carries no signature or a malformed
# one. Whether the signature holds is for the caller, with the identity it
# has.
proc ::xmpp::client::pte_seal::signature {acc context ts node} {
    set ns [kindOf $node]
    set sigNode [lindex [xsearch $node sig] 0]
    if {$sigNode eq ""} { error "not signed" }
    set dev [xsearch $sigNode -get @by]
    set payload [lindex [xsearch $node payload] 0]
    set keys {}
    if {![isDeviceId $dev] || $payload eq "" || [catch {
        set sig [binary decode base64 -strict [xsearch $sigNode -get body]]
        set iv [binary decode base64 -strict [xsearch $payload -get @iv]]
        set ct [binary decode base64 -strict [xsearch $payload -get body]]
        xsearch $node key -script keyNode {
            set rid [xsearch $keyNode -get @rid]
            if {![isDeviceId $rid]} { error "not a device id" }
            lappend keys [list $rid [binary decode base64 -strict [xsearch $keyNode -get body]]]
        }
    }] || [string length $sig] != 64} { error "malformed signature" }
    if {[catch {sigMessage $acc $dev $context $ts $iv $ct $keys $ns} msg]} {
        error "malformed signature"
    }
    return [list $dev $msg $sig]
}

# The text of a sealed envelope for device $dev holding the seal private
# key $priv; an error when no key is for $dev or anything fails to open.
proc ::xmpp::client::pte_seal::open {context ts node dev priv} {
    set ns [kindOf $node]
    set wrapped ""
    xsearch $node key -script keyNode {
        if {$wrapped eq "" && [xsearch $keyNode -get @rid] eq $dev} {
            set wrapped [xsearch $keyNode -get body]
        }
    }
    if {$wrapped eq ""} { error "no key for this device" }
    set payload [lindex [xsearch $node payload] 0]
    if {$payload eq ""} { error "no payload" }
    if {[catch {
        set wrapped [binary decode base64 -strict $wrapped]
        set iv [binary decode base64 -strict [xsearch $payload -get @iv]]
        set ct [binary decode base64 -strict [xsearch $payload -get body]]
    }]} { error "not base64" }
    if {[catch {tacky::crypto::box_open [label $ns] $priv $wrapped} key]} { error "the key does not open" }
    if {[catch {aad $context $ts $ns} ad] || [catch {tacky::crypto::aead_open $key $iv $ad $ct} plain]} {
        error "the draft does not open"
    }
    if {[catch {encoding convertfrom -profile strict utf-8 $plain} text]} {
        error "the draft is not UTF-8"
    }
    return $text
}
