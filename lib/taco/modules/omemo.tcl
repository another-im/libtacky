# taco_omemo - OMEMO (XEP-0384) for one account: the XMPP half.
#
# The seam (PLAN.md §5): C owns everything that is OMEMO, Tcl owns everything
# that is XMPP. `tacky-omemo`, reached through the `tackyomemo` extension, decides
# trust, fans a message out to the right devices, runs the ratchet, rotates and
# refills keys, and journals every change as a record. This module fetches and
# publishes PEP nodes, puts <encrypted/> into and takes it out of <message/>,
# commits the records through the account's store, and raises the bus events
# the rest of Tacky already listens for.
#
# OMEMO 2 is switched off for now (V2_ENABLED, below: the user's ruling of
# 2026-10-01): only OMEMO 0.3 is spoken, both ways, and what follows about
# :2 and the double envelope holds once the switch is on again.
#
# Both deployed generations are spoken: OMEMO 0.3 (`legacy`,
# eu.siacs.conversations.axolotl -- Conversations, Gajim) and OMEMO 2 (`v2`,
# urn:xmpp:omemo:2). Both device lists are published and either <encrypted/>
# namespace is accepted. A 1:1 message goes out as the old stack sent it
# (reports/OMEMO_issues.md §5; the user's ruling of 2026-10-01): an OMEMO 2
# element for every device on the :2 lists, the peer's and ours, and when
# some device is on a legacy list alone, an OMEMO 0.3 element beside it for
# those devices -- the double envelope, legacy first, each under its own key
# (EncryptDual). A device on both lists gets only the :2 one, the profile
# that binds a message to its sender, recipient and time (XEP-0420).
#
# Downgrade protection: a device proven to speak :2 (a :2 bundle that
# verified, a :2 message that decrypted -- the library keeps it, sticky) is
# never sent legacy in a 1:1 chat, and a legacy message from it is refused
# (DoDecrypt); a room where some member speaks only legacy is the exception
# (EncryptRoom, RoomAllowsLegacy).
# A server that withholds the :2 node so that the chat falls back to legacy
# gets a send that fails closed for that device, and a trust list whose row
# says `downgrade`; listing alone proves nothing, since the server writes
# the lists.
#
# Public API (UI-facing tackymethods; all accept -command/-onerror):
#   tacky omemo device_id       -acc $jid                    -> int, 0 until
#                     the identity exists (a new account: see <IdentityReady>)
#   tacky omemo account_jid     -acc $jid                    -> bare jid
#   tacky omemo own_fingerprint -acc $jid                    -> hex or {}
#   tacky omemo device_list      -acc $jid -jid $j            -> list of dev ids
#   tacky omemo trust           -acc $jid -jid $j -device $d -state $s
#   tacky omemo accept_identity -acc $jid -jid $j -device $d -> accept a changed key
#   tacky omemo reset_sessions  -acc $jid -jid $j            -> devices re-keyed
#   tacky omemo trust_list      -acc $jid -jid $j            -> list of dicts
#                     {device trust active fingerprint new_fingerprint label
#                      profiles downgrade}
#   tacky omemo blind_trust     -acc $jid                    -> 0|1 (BTBV)
#   tacky omemo set_blind_trust -acc $jid -value 0|1
#   tacky omemo set_enabled     -acc $jid -jid $j -value 0|1 -> per-chat toggle
#   tacky omemo is_enabled      -acc $jid -jid $j            -> 0|1
#   tacky omemo chat_state      -acc $jid -jid $j            -> OmemoChatState
#                     {jid enabled explicit peer_supports reason}: is_enabled
#                     with whether the user chose it and why
#   tacky omemo room_status     -acc $jid -jid $room         -> OmemoRoomStatus
#   tacky omemo own_devices     -acc $jid                    -> OmemoOwnDevice list,
#                     our published identities under both profiles (async)
#   tacky omemo wipe_own_device -acc $jid -device D ?-profile legacy|v2|both?
#   tacky omemo wipe_own_devices -acc $jid ?-profile P? ?-include_self 0|1?
#   tacky omemo forget_inactive -acc $jid -jid $jid   -> count
#       the keys and trust rows of $jid's devices no list names any more
#                     -> OmemoWipe (async; see "Our own identities")
#   (is_enabled, set_enabled and trust_list take a room's bare JID too: see
#   "Group chats" below)
#
# Group chats (XEP-0384 §5.7). A room is eligible when it is members-only
# and non-anonymous: only then does the room tell us every reader's real
# JID, which is what the keys are wrapped for. A message to an eligible room
# with OMEMO on is encrypted to every device of every member (owner, admin
# and member affiliations: `muc members` at the join, then each occupant
# presence and each affiliation change) and to our own devices, under the
# profile every member lists a device under, :2 first; one element, since a
# room has no per-device choice to make: with a member that speaks only
# legacy the whole room is legacy. It fails closed per
# member, as Conversations does: a member none of whose devices can be
# encrypted to stops the send (omemo <MembersUnreachable>) rather than being
# left out of it. A room message is read with the key of its sender's real
# JID, which comes from the room -- the occupant's presence, or for the
# archive the occupant-id the room vouches for -- and never from the nick or
# anything the occupant wrote.
#
# Async (plain method; pass -command):
#   $client omemo prepare_chat -jid $j ?-command cb?         -> warms peer cache
#
# Internal (callers are taco_message and taco_client):
#   $client omemo encrypt_message $chat_jid $plaintext ?extra?
#                     -> the <encrypted/> nodes of a message, legacy first
#                     or -errorcode TACO_OMEMO_NOT_READY / TACO_OMEMO_TERMINAL
#   $client omemo encrypt $chat_jid $plaintext              -> one <encrypted/> node
#                     under the first profile that reaches the peer (an
#                     element carried by something other than a message)
#   $client omemo OnMessage $stanza                         -> 1 if claimed
#   $client omemo decryptForwarded $msgNode ?$ts?           -> plaintext stanza
#       ($ts: the archive's stamp, microseconds, the sender's last activity)
#   $client omemo IsEnabled $peerJid
#   $client omemo usable $peerJid                          -> 1 when a ratchet is
#       up and the chat is on: what taco_calls asks before it announces a device
#   $client omemo usableAnnounced $peerJid                 -> the same for a peer
#       that announced a device in a call: only the user's switch turns it off
#   $client omemo decryptElement $encNode $peerJid         -> dict {status ok
#       plaintext T device D fingerprint F trust S}, or {status <why> reason R
#       device D}: an <encrypted/> carried by something other than a <message/>
#   $client omemo trustOf $peerJid $device                 -> trust word, or ""
#   $client omemo encrypt_item $targetJid $payloadNode     -> a XEP-0477 (PTE)
#       <encrypted xmlns='urn:xmpp:pte:0' type='urn:xmpp:omemo:2'/> around an
#       OMEMO 2 element whose envelope's <content/> is $payloadNode: a pubsub
#       item for $targetJid's devices and ours (our own bare JID: our own
#       devices alone). :2 only; raises as `encrypt` does, and
#       {TACO_OMEMO_TERMINAL V2_OFF} while OMEMO 2 is switched off
#   $client omemo decrypt_item $pteNode $fromJid           -> the payload node
#       of such an item published by $fromJid; opens once per device (see
#       there), an error {TACO_PTE ...} otherwise
#
# Events (tacky listen / observe; noun-named ones are pullable):
#   omemo <TrustList>           -jid $peerJid -trustList L         [pullable]
#   omemo <BlindTrust>          -value 0|1                         [pullable]
#   omemo <Enabled>             -jid $peerJid -value 0|1           [pullable]
#   omemo <ChatState>           -jid $peerJid -state S             [pullable]
#       S an OmemoChatState; sent on set_enabled and when a peer's device
#       list changes what the default is (the list arrived, or was empty)
#   omemo <TrustChanged>        -jid $peerJid -device D -state S
#   omemo <FingerprintChanged>  -jid $peerJid -device D -fingerprint H
#   omemo <DecryptFailed>       -jid $peerJid -device D -reason R -text T ?-room R?
#       R one of DECRYPT_FAILED's words (below); T the placeholder shown instead
#   omemo <RoomStatus>          -jid $room -status S               [pullable]
#   omemo <MembersUnreachable>  -jid $room -members L  a send failed closed for L
#   omemo <IdentityReady>       -device D -fingerprint H  a new account's identity
#                               was made (a stored one is there from the start)
#
# Internal bus only ($client bus):
#   omemo:<SessionReady>        -jid $peerJid    a peer became sendable-to
#   omemo:<DevicelistResolved>  -jid $peerJid    a peer's list arrived (or is known empty)
#   omemo:<SelfReady>                            our own lists/bundles settled
#   omemo:<Devicelist>          -jid $peerJid -devices L -labels {dev label ...}  raw list delta
#                               (labels: the :2 ones whose labelsig verified)
#
# Storage: module_state rows under module `omemo` in the account's store, one
# row per library record (identity, prekey/<id>, spk/<id>,
# session/<legacy|v2>/<jid>/<dev> -- a device speaking both generations has
# one ratchet under each -- peer/<jid>/<dev>, trust/<jid>/<dev>). The records
# are opaque here. A store from before sessions were per profile holds
# session/<jid>/<dev> rows; the library moves them on the first load
# (tacky_omemo.h, ao_session_restore_finish) and LoadAccount commits the move.
# Device lists and bundles are not stored: they are what the server said this
# connection, and are fetched again on the next one, as every client does.
#
# Security invariants kept from the previous implementation:
#   1. A changed identity key sticks as `compromised` until the user accepts it
#      (accept_identity); nothing here clears it on its own.
#   2. encrypt never falls back to cleartext: it returns an <encrypted/> node
#      or raises. taco_message surfaces the error as a send failure.
#   3. Records are committed *before* the journal is cleared, so a consumed
#      chain key is never lost between the two.

package require tackyomemo

namespace eval ::taco::omemo {
    variable NS_PUBSUB       http://jabber.org/protocol/pubsub
    variable NS_PUBSUB_OWNER http://jabber.org/protocol/pubsub#owner
    variable NS_EME          urn:xmpp:eme:0
    variable NS_SCE          urn:xmpp:sce:1
    variable NS_CLIENT       jabber:client
    variable NS_HINTS        urn:xmpp:hints
    # The cleartext <body/> beside an OMEMO message's ciphertext (XEP-0384
    # §7, message.tcl BuildMessageStanza): what a client that cannot read
    # OMEMO shows. Never shown here: SynthesisePlain puts the decrypted text,
    # or a placeholder, in its place.
    variable FALLBACK_BODY "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
    variable NS_DISCO_ITEMS  http://jabber.org/protocol/disco#items
    # Whether OMEMO 2 is spoken at all. Off (the user's ruling of 2026-10-01:
    # master and 0.9.9-alpha speak OMEMO 0.3 alone, both ways), the module
    # is legacy-only:
    #   - no :2 device list or bundle is published, fetched or subscribed to:
    #     PROFILES below is `legacy` alone, and every loop over the profiles
    #     goes through it;
    #   - a 1:1 message is one legacy element (encrypt_message, EncryptWith),
    #     so message.tcl puts no :2 EME marker beside it;
    #   - a :2 <encrypted/> that comes in is never decrypted: beside a legacy
    #     one the legacy one is read (FindEncrypted), alone it is answered as
    #     a message with no key for this device -- the placeholder and
    #     <DecryptFailed> reason `not_for_us`, as for a sender whose copy of
    #     our list is stale (DoDecrypt), never the library;
    #   - the downgrade rule is lifted both ways (downgradeRule): a peer's
    #     device we once saw speak :2 -- a proof the library keeps in its
    #     stored rows -- has no :2 keys of ours to write to and none of its
    #     own we would use, so legacy is no downgrade anyone on the path
    #     chose; trust_list's `profiles` and `downgrade` say the same.
    # The :2 code stays, and this is the one switch that turns it back on:
    # 1 restores the dual stack exactly.
    variable V2_ENABLED 0
    # Order matters: the first profile a peer has devices under is the one a
    # single element goes out under (encrypt, a room's message). :2 first --
    # see the header -- when it is spoken at all (V2_ENABLED).
    variable PROFILES [expr {$V2_ENABLED ? {v2 legacy} : {legacy}}]
    # The module name of our module_state rows.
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
        downgrade  {[OMEMO] Refused: sent with OMEMO 0.3 by a device that speaks OMEMO 2}
        sce        {[OMEMO] Refused: the message names another sender or recipient}
        unknown_sender {[OMEMO] Could not decrypt message: the room did not say who sent it}
    }
    # The module name of the group-chat rows (RoomMemory): kept apart from
    # MODULE, whose every row LoadAccount hands to the library.
    variable MUC_MODULE omemo_muc
    # The module name of what we remember of our own devices (IdlePrunedAt).
    variable OWN_MODULE omemo_own
    # The module name of the keys the user trusted themselves (Verified):
    # "jid device" -> the fingerprint they trusted. Blind trust writes none,
    # so a key trusted that way is told apart from one a person vouched for.
    variable VERIFIED_MODULE omemo_verified
    # How often, and how soon, a device of ours that has only just been
    # listed is asked for its bundle again when it is not there yet: a new
    # device publishes its list before its bundle (OwnBundleGone).
    variable NEW_OWN_RECHECK_MS 2000
    variable NEW_OWN_RECHECKS 3
    # The affiliations that read a members-only room.
    variable MEMBER_AFFILIATIONS {owner admin member}

    # Why a MucRoomInfo is no room for OMEMO (taco_omemo RoomReasons).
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
    # One-time pre-keys a fresh identity offers (the library refills to this).
    variable PRE_KEYS 100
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
    # Minimum interval between heals of one peer device. The library has the
    # same window, but forgets it when its cache is cleared on disconnect; this
    # copy survives a reconnect so two confused clients cannot re-key in a loop
    # across reconnects either.
    variable HEAL_WINDOW_MS 60000
    # SCE padding (Plaintext): a :2 envelope is padded to at least
    # SCE_PAD_MIN bytes, then by 0..SCE_PAD_RANDOM random bytes more.
    variable SCE_PAD_MIN 256
    variable SCE_PAD_RANDOM 200

    # Whether there is a real ratchet behind `tackyomemo`.
    #
    # A build without one substitutes a stub that `package provide`s 0.0 --
    # lib/stubs, for a desktop build made without tacky-omemo. (The browser
    # has the real one: platforms/wasm.mk compiles tacky-omemo, libomemo-c
    # and native/tacky-omemo/tcl/tackyomemo.c under emcc and the worker registers
    # Tackyomemo_Init; its tcl/stubs carries no tackyomemo.) Two things turn
    # on the answer and they have to agree: whether the client advertises the
    # OMEMO feature, and whether it tries to encrypt. Claiming one without the
    # other is how a client comes to promise something it cannot do -- or to
    # sit on messages it will never send.
    #
    # A proc rather than the expression inlined, so a test can build a client
    # that believes it has no extension without uninstalling one.
    proc extension_present {} {
        return [expr {[package provide tackyomemo] ne "0.0"}]
    }

    # A fresh identity for $jid, the library choosing its device id. A proc,
    # as extension_present is, so a test can have the library choose an id
    # it wants to see refused (EnsureAccount).
    proc newAccount {jid} {
        variable PRE_KEYS
        tacky::omemo::new $jid 0 $PRE_KEYS [clock seconds]
    }

    # Draws of a device id before a fresh identity gives up on finding one
    # that neither of our published lists holds. With ids from 2^31 a second
    # draw is already a curiosity; the bound is only there so a list naming
    # every id cannot spin the loop.
    variable NEW_DEVICE_DRAWS 32
    # A fresh identity waits for both of our lists; one whose fetch failed for
    # a passing reason is asked for again after this long, doubled at each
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
    # that profile, and a send asks for it again too (EncryptWith).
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

    proc ns {profile} { tacky::omemo::profile_namespace $profile }

    # Whether the downgrade rule holds: a peer's device proven to speak :2
    # is never sent legacy in a 1:1 chat, and a legacy message from one is
    # refused. Only while :2 is spoken (V2_ENABLED): with it off legacy is
    # the one profile there is, and refusing it to a device on its stored
    # :2 proof would leave that device with nothing at all.
    proc downgradeRule {} { variable V2_ENABLED; return $V2_ENABLED }

    # The profile a node's namespace belongs to, or "" for a foreign one.
    proc profileOf {node} { tacky::omemo::profile_from_namespace [dict get $node ns] }

    # =====================================================================
    # The OMEMO elements
    # =====================================================================
    #
    # tackyomemo takes and returns dicts of bytes; what the two profiles disagree
    # about is element names, attribute names and nesting, which is XMPP. So
    # the schema lives here, in the module that already builds every other
    # stanza, and this is the only place in the tree that knows an OMEMO
    # element by name.
    #
    #   <list/> | <devices/>   <-> a list of device ids
    #   <bundle/>              <-> {profile identity_key signed_pre_key
    #                               signed_pre_key_id signature prekeys}
    #   <encrypted/>           <-> {profile sender_device keys iv payload}

    # Values travel base64 in the XML and as bytes everywhere else. Long
    # values are wrapped by some publishers, so whitespace goes before a
    # strict decode: anything else in there is a malformed bundle, not a
    # line break.
    # The :2 bundles node: one node for every device, an item each.
    proc v2BundlesNode {} { tacky::omemo::bundles_node v2 1 }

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

    proc b64out {bytes} { binary encode base64 $bytes }
    proc b64in {text} {
        binary decode base64 -strict [regsub -all {[ \t\r\n]} $text ""]
    }

    # ---- device list ----

    proc deviceListTag {p} { expr {$p eq "v2" ? "devices" : "list"} }

    # Ids out of an already-located <list/> or <devices/>. One unusable id does
    # not condemn the rest: dropping the whole list would make every other
    # device of that peer unreachable.
    proc deviceListFromNode {node {skippedVar ""} {labelsVar ""}} {
        if {$skippedVar ne ""} { upvar 1 $skippedVar skipped }
        if {$labelsVar ne ""} { upvar 1 $labelsVar labels }
        set skipped [list]
        set labels [dict create]
        set ids [list]
        foreach d [xsearch $node device] {
            set id [xsearch $d -get @id]
            if {[string is entier -strict $id] && $id > 0 && $id <= 0x7fffffff} {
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

    # A <bundle/> node as the dict tackyomemo takes. Raises if a required field is
    # missing; an empty <prekeys/> is not refused here, because the library
    # answers that with NO_PREKEYS and the caller logs the device as
    # unreachable rather than as malformed.
    #
    # Two things a real peer does that a fixture did not. One unusable pre-key
    # is skipped rather than fatal, for the reason the device list gives above:
    # the library needs one usable key, and refusing the whole publication
    # makes the device unreachable. And a required element that is present but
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
            return -code error -errorcode {TACO_OMEMO EMPTY_BUNDLE} \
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
                return -code error -errorcode {TACO_OMEMO EMPTY_BUNDLE} \
                    "bundle's $what is empty"
            }
        }
        return $out
    }

    # Pre-key ids are uint32, not device ids: the 2^31 bound and the reserved
    # top bit are XEP-0384's rule for addressing a device, and applying it here
    # threw away bundles a peer had published perfectly well (tackyomemo.c). The
    # signed pre-key takes `min 0`, because a client that never rotated its
    # first one publishes id 0 and the library has always accepted that.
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
    proc keyFromNode {k jid} {
        set flag [xsearch $k -get @prekey]
        if {$flag eq ""} { set flag [xsearch $k -get @kex] }
        return [dict create \
            device [xsearch $k -get @rid] \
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

    # An <encrypted/> node as the dict tackyomemo takes. The caller has already
    # checked @sid; everything else the library range-checks for itself.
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
            sender_device [xsearch $header -get @sid] \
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

    # The SCE envelope (XEP-0420) is the one place OMEMO moves XML as *text*:
    # for :2 the plaintext the ratchet encrypts is a serialised element,
    # written before encrypting and parsed after decrypting. It is never an
    # element on the wire -- it is inside the ciphertext -- so it is the one
    # thing here the stream's own parser never saw. Both directions go through
    # the same minidom the stream uses; nothing in Tcl reads or writes XML.
    proc envelopeToText {node} { ::tacky::xml::write $node }
    proc envelopeFromText {text} { ::tacky::xml::parse $text }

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
        urn:libtacky:p2p:0                  p2p
        urn:xmpp:fallback:0                   fallback
    }

    # A XEP-0082 DateTime (CCYY-MM-DDThh:mm:ss[.sss](Z|+hh:mm|-hh:mm)) as
    # unix seconds, or "" when it is not one.
    proc parseStamp {stamp} {
        if {![regexp {^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?(Z|[+-]\d\d:\d\d)$} \
                $stamp -> base frac tz]} { return "" }
        if {[catch {clock scan $base -format %Y-%m-%dT%H:%M:%S -gmt 1} t]} { return "" }
        if {$tz ne "Z"} {
            scan [string range $tz 1 end] %d:%d hh mm
            set off [expr {($hh * 60 + $mm) * 60}]
            set t [expr {[string index $tz 0] eq "+" ? $t - $off : $t + $off}]
        }
        return $t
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
    # Whether an envelope child is the server's to say, and so dropped. The
    # ciphertext and its markers have no business inside either.
    proc serverSide {node} {
        variable SERVER_SIDE
        if {[dict get $node tag] in {encrypted encryption body}} { return 1 }
        return [inTable $SERVER_SIDE $node]
    }
}

snit::type taco_omemo {
    option -client -readonly yes

    variable client
    # The account's taco_store and its storage account id.
    variable store ""
    variable accountId ""
    variable accountJid ""
    # The tackyomemo account handle. "" until the identity has been loaded or
    # generated, which happens at construction for an existing account and,
    # for a new one, after <Ready> once our device lists have answered
    # (AwaitOwnListsForNewDevice): generating an identity belongs to a
    # connected account, and its device id must be free on both lists.
    variable H ""

    # The handle itself, for a test that asks the library what the module
    # would not otherwise say (trust of a device, the devices with a session).
    # Not a tackymethod: nothing over the JSON pipe has a use for a handle.
    method handle {} { return $H }

    # Device lists as last applied, {jid profile} -> devices. The library
    # keeps them too; this copy exists only to notice a change.
    variable Lists
    # [jid p] -> {device {label L labelsig S} ...}: the labels a :2 list
    # carried, as published, verified only when read (DeviceLabel).
    variable Labels {}
    # In-flight fetches: {jid profile} -> callbacks, {jid device profile} ->
    # callbacks, and the give-up timers for the latter. A bundle fetch has
    # waiters from when it is asked for, and a timer only while it is on the
    # wire; before that its key waits in BundleQueue.
    variable ListWaiters
    variable BundleWaiters
    variable BundleTimers
    variable BundleQueue {}
    # {jid device profile} -> earliest clock-ms a heal may run again. Kept
    # across reconnects on purpose (see HEAL_WINDOW_MS). Per profile, since a
    # device holds a session under each and either can break alone
    # (reports/OMEMO_issues.md §4); so are the two postponements below.
    variable HealAt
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
    variable OwnPruned {}
    variable OwnPruneToken ""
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
    # The library's status for the last element DoDecrypt opened; read by
    # openKeyTransport, whose caller wants the reason a key transport did not
    # open where the outcome table folds every payload-less case into one.
    variable KtStatus ""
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

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        foreach v {Lists ListWaiters BundleWaiters BundleTimers HealAt PostponedHeals PostponedBeats} {
            set $v [dict create]
        }
        # Known before the stream binds, so an offline account still answers
        # the introspection methods. Only a test client has no jid to derive.
        catch {set accountJid [jid bare [$client cget -jid]]}
        $self LoadAccount

        # Only with a real extension behind us.
        #
        # A build whose `tackyomemo` is a stub (lib/stubs, which `package
        # provide`s 0.0) has no ratchet, so registering these would be worse than doing nothing: the
        # `+notify` feature tells every server and contact that this client
        # does OMEMO, and they would encrypt to something that cannot decrypt.
        # Not claiming the feature is the same rule the stubs follow.
        #
        # The module itself is still installed, and deliberately. Its methods
        # are called on the message path whether or not anything is encrypted
        # -- `decryptForwarded` returns a plaintext stanza untouched -- so a
        # client without it cannot ingest a message at all. What needs the
        # extension refuses when it is reached, which for a plaintext
        # conversation is never.
        if {![::taco::omemo::extension_present]} {
            jlog warn "OMEMO is unavailable: tackyomemo is a stub in this build"
            set HaveExtension 0
            return
        }
        foreach p $::taco::omemo::PROFILES {
            set node [tacky::omemo::devices_node $p]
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
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach p $::taco::omemo::PROFILES {
            catch {$client pubsub unhandler [tacky::omemo::devices_node $p]}
        }
        catch {after cancel $RepublishToken}
        catch {after cancel $NewDeviceRetry}
        dict for {key retry} $ListRetries { catch {after cancel [dict get $retry token]} }
        $self CancelOwnGone
        $self CancelBundleTimers
        if {$H ne ""} { catch {tacky::omemo::close $H}; set H "" }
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
    # Persistence
    # =====================================================================

    # Write every record the library has journaled as one storage group, then
    # clear the journal. The order is the whole contract (tacky_omemo.h,
    # "persistence"): clearing first would lose a consumed chain key and make
    # every later message from that device unreadable. A failed commit leaves
    # the journal in place, so the next Commit carries the records again.
    #
    # `commit` rather than `submit`: these rows have no message ack to gate
    # on, and a ratchet that is in memory but not on disk is exactly the
    # state a crash must not find.
    method Commit {} {
        if {$H eq ""} return
        set ops [list]
        foreach rec [tacky::omemo::pending $H] {
            switch -- [lindex $rec 0] {
                put {
                    lappend ops [::tacky::storage::op_module_put $accountId \
                        $::taco::omemo::MODULE [lindex $rec 1] [lindex $rec 2]]
                }
                delete {
                    lappend ops [::tacky::storage::op_module_delete $accountId \
                        $::taco::omemo::MODULE [lindex $rec 1]]
                }
            }
        }
        if {![llength $ops]} return
        $store commit $ops
        tacky::omemo::pending_clear $H
    }

    # Rebuild the account from its stored records. Restoring is silent (no
    # records come back out) and order-independent. Rows without an identity
    # are treated as no account; anything else that fails to restore is raised,
    # because quietly generating a new identity over a corrupt store would show
    # every peer a changed key.
    method LoadAccount {} {
        if {$H ne "" || $accountJid eq ""} { return [expr {$H ne ""}] }
        set rows [$store module_prefix $accountId $::taco::omemo::MODULE]
        if {![llength $rows]} { return 0 }
        set h [tacky::omemo::open $accountJid]
        if {[catch {
            foreach {key value} $rows { tacky::omemo::restore $h $value }
            tacky::omemo::restore_finish $h
        } err opts]} {
            tacky::omemo::close $h
            if {[lindex [dict get $opts -errorcode] 3] eq "NO_SESSION"} { return 0 }
            return -options $opts $err
        }
        set H $h
        # Silent, but for the one-time move of a store written before
        # sessions were kept per profile: its journal is committed here, so
        # the rows are moved on disk before anything else writes.
        $self Commit
        return 1
    }

    # A new identity for an account that has none -- and, when the store
    # already holds what we know of peers, that knowledge with it.
    #
    # A backup import (tacky-storage, backup.rs) makes the restored
    # store a new device: it drops `identity`, `prekey/*`, `spk/*` and
    # `session/*` so the library generates a fresh identity and device id
    # here, but keeps `peer/*` and `trust/*`, which are what the user verified
    # rather than what the device derived. LoadAccount fed them to a context
    # it then closed on NO_SESSION, so before this they took effect only at
    # the *next* launch: the first session TOFU'd every peer afresh, encrypted
    # to a device the user had marked untrusted, and rewrote its rows on
    # Commit. Restoring them into the new handle is allowed by the library
    # (ao_account_restore stores a peer identity or trust row without an
    # identity of our own; only restore_finish wants one, and a `new` handle
    # needs no finish), and the handle is live, so each restore journals the
    # same row back, which the Commit below writes unchanged. Sessions and
    # key material are not carried over: they belonged to the old identity.
    # An account with no rows at all restores nothing, as before.
    #
    # $taken are the device ids our published lists already hold. A fresh
    # device id must be none of them: a device publishing under another's id
    # overwrites that device's bundle, and each then reads the other's
    # messages as broken. The library chooses the id; one it chose on a list
    # is drawn again, before anything is restored, journaled or published.
    method EnsureAccount {{taken {}}} {
        if {[$self LoadAccount]} return
        for {set draw 1} {1} {incr draw} {
            set h [::taco::omemo::newAccount $accountJid]
            set dev [tacky::omemo::device_id $h]
            if {$dev ni $taken} break
            tacky::omemo::close $h
            jlog inform "OMEMO new device id $dev is already on our device list; drawing again"
            if {$draw >= $::taco::omemo::NEW_DEVICE_DRAWS} {
                error "OMEMO: no free device id in $draw draws"
            }
        }
        if {[catch {
            foreach prefix {peer/ trust/} {
                foreach {key value} [$store module_prefix $accountId \
                        $::taco::omemo::MODULE $prefix] {
                    tacky::omemo::restore $h $value
                }
            }
        } err opts]} {
            tacky::omemo::close $h
            return -options $opts $err
        }
        set H $h
        $self Commit
        # Until now device_id answered 0 and own_fingerprint nothing, and a
        # new account's lists can answer after <CatchupDone>: tell the host.
        $client emit omemo <IdentityReady> -device [tacky::omemo::device_id $H] \
            -fingerprint [tacky::omemo::fingerprint $H]
    }

    # =====================================================================
    # Lifecycle
    # =====================================================================

    method OnReady {args} {
        if {$Connected} { $self OnDisconnect }
        set Connected 1
        set accountJid [jid bare [$client cget -jid]]
        $self NoteWatching
        if {![$self LoadAccount]} {
            # A fresh identity: its device id is chosen against both of our
            # published lists, so they are read before it exists, and before
            # anything is published under it.
            $self AwaitOwnListsForNewDevice
            return
        }
        # Key schedule before publishing, so the bundle that goes out is the
        # rotated and refilled one.
        if {[tacky::omemo::maintain $H [clock seconds]]} { $self Commit }
        # The bundle before the list: a list that has to be republished
        # with this device on it waits until the bundle is there (ListHeld).
        foreach p $::taco::omemo::PROFILES {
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
        foreach p $::taco::omemo::PROFILES {
            $self FetchDevicelist $accountJid $p [mymethod OnOwnListForNewDevice]
        }
    }

    method OnOwnListForNewDevice {jid p devices known {final 0}} {
        # Disconnected since, or created already.
        if {!$AwaitingNewDevice || $H ne ""} return
        if {!$known} {
            if {!$final && $NewDeviceTries < $::taco::omemo::NEW_DEVICE_RETRIES} {
                # A passing failure: the list may be there and we cannot see
                # it yet, so an id cannot be checked against it. Ask again
                # shortly, and a while longer each time.
                jlog warn "OMEMO own $p device list unavailable; the new device waits for it"
                if {$NewDeviceRetry eq ""} {
                    set NewDeviceRetry [after [expr {$::taco::omemo::NEW_DEVICE_RETRY_MS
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
                # again below (RetryDevicelist), by every send (EncryptWith)
                # and by a +notify.
                jlog warn "OMEMO own $p device list still unavailable after\
                    $NewDeviceTries more tries; the new device goes ahead, and is put\
                    on that list once it can be read"
                lappend NewDeviceUnread $p
            }
        }
        if {$p ni $NewDeviceUnread} { dict set NewDeviceLists $p $devices }
        foreach q $::taco::omemo::PROFILES {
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
        foreach q $::taco::omemo::PROFILES {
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
        if {!$AwaitingNewDevice || $H ne ""} return
        foreach p $::taco::omemo::PROFILES {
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
        $self StoreWatched
        $self CancelBundleTimers
        catch {after cancel $RepublishToken}
        set RepublishToken ""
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
        foreach v {Lists ListWaiters BundleWaiters PostponedHeals PostponedBeats Rooms} { set $v [dict create] }
        set BundleQueue {}
        set mamHadOmemo 0
        set PostponedRepublish 0
        if {$H ne ""} { tacky::omemo::clear_cache $H }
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
            foreach p $::taco::omemo::PROFILES { $self PublishBundle $p }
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
            -payload [j pubsub -ns $::taco::omemo::NS_PUBSUB {
                j items -node [tacky::omemo::devices_node $p]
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
            # taken the same way, so the send is decided rather than held:
            # the choice of profile rests on the lists, and the device a
            # withheld list would downgrade is protected by what the library
            # has proven, not by the list (encrypt). A passing failure (a
            # timeout, the peer's server unreachable, a wait-type error) is
            # no answer: recorded empty it failed every send to the peer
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
            set final [::taco::omemo::listErrorIsFinal $stanza]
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
        if {$jid ne $accountJid && $tries >= $::taco::omemo::LIST_RETRIES} {
            jlog warn "OMEMO $p device list of $jid unavailable after $tries tries;\
                asked for again at the next send"
            return
        }
        set delay [expr {$::taco::omemo::LIST_RETRY_MS << min($tries, 16)}]
        if {$jid eq $accountJid} {
            set delay [expr {min($delay, $::taco::omemo::OWN_LIST_RETRY_MAX_MS)}]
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
    method ParseDevicelist {stanza p {foundVar ""}} {
        if {$foundVar ne ""} { upvar 1 $foundVar found }
        set found 0
        set node [::taco::omemo::listElementOf $stanza $p]
        if {$node eq ""} { return [list] }
        set found 1
        set skipped [list]
        set labels [dict create]
        if {[catch {::taco::omemo::deviceListFromNode $node skipped labels} devices]} {
            jlog warn "OMEMO $p device list unreadable: $devices" -stanza $stanza
            return [list]
        }
        set from [xsearch $stanza -get @from]
        dict set Labels [list [expr {$from eq "" ? $accountJid : [jid bare $from]}] $p] $labels
        if {[llength $skipped]} {
            jlog warn "OMEMO $p device list from [xsearch $stanza -get @from]:\
                ignoring unusable device id(s) ([join $skipped {, }])"
        }
        return $devices
    }

    # Hand a list to the library and react: republish our own when we are
    # missing from it, tell the sender side a peer's list is known, and fetch
    # bundles for devices we have no session with yet.
    method ApplyDevicelist {jid p devices} {
        if {$H eq ""} return
        # What the chat's default was before this list, to tell the host
        # when the list changed it (<ChatState>, <Enabled>).
        set before [expr {$jid eq $accountJid ? "" : [$self ChatState $jid]}]
        set key [list $jid $p]
        set changed [expr {![dict exists $Lists $key]
            || [lsort -integer [dict get $Lists $key]] ne [lsort -integer $devices]}]
        dict set Lists $key $devices
        tacky::omemo::set_device_list $H $jid $p $devices
        $self Commit

        if {$jid eq $accountJid} {
            set own [tacky::omemo::own_device_list $H $p]
            if {[dict get $own needs_publish]} {
                if {[dict exists $ListHeld $p]} {
                    # Our bundle is not published yet: ReleaseOwnList does it.
                    dict set ListHeld $p 1
                } else {
                    $self PublishDevicelist $p [dict get $own devices]
                }
            }
            $self WarmBundles $jid $p $devices
            $self PruneIdleOwn $p $devices
            # Account-level prerequisites for sending (our own devices are
            # part of every recipient set) are in place: wake parked sends.
            $client bus publish omemo:<SelfReady>
            return
        }
        if {$changed} {
            $client bus publish omemo:<Devicelist> -jid $jid -devices $devices \
                -labels [$self DeviceLabels $jid $devices]
            $self EmitTrustList $jid
        }
        set after [$self ChatState $jid]
        if {$after ne $before} {
            if {[dict get $after enabled] != [dict get $before enabled]} {
                $client emit omemo <Enabled> -jid $jid -value [dict get $after enabled]
            }
            $client emit omemo <ChatState> -jid $jid -state $after
        }
        # Unconditional: a never-seen peer resolving to an empty list is a
        # no-change, and exactly the case where a parked send must be told.
        $client bus publish omemo:<DevicelistResolved> -jid $jid
        $self WarmBundles $jid $p $devices
        $self WakeRoomsOf $jid
    }

    # Fetch the bundle of every listed device we cannot yet talk to, so the
    # trust UI has fingerprints before any message, and encrypt finds the
    # bundle cached instead of holding the send for a round trip per device.
    # Devices the user blocked are left alone. Blind trust off is *not* a
    # reason to skip: those are the devices whose fingerprint the user needs.
    method WarmBundles {jid p devices} {
        set rows [dict create]
        foreach row [tacky::omemo::peer_devices $H $jid] {
            dict set rows [dict get $row device] $row
        }
        foreach dev $devices {
            if {$jid eq $accountJid && $dev == [tacky::omemo::device_id $H]} continue
            if {[dict exists $rows $dev]} {
                set row [dict get $rows $dev]
                # A session under the other profile is no session under this
                # one: a device that also speaks $p gets that bundle too.
                if {$p in [dict get $row sessions]} continue
                if {[dict get $row trust] in {untrusted compromised}} continue
            }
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
    method retireDevice {} {
        if {$H eq "" || $accountJid eq ""} return
        set own [tacky::omemo::device_id $H]
        foreach p $::taco::omemo::PROFILES {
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
        set labels [dict create]
        if {$p eq "v2" && $H ne ""} {
            # Every other device's label rides along as it was published;
            # ours is (re)signed here, so a name change on this device is
            # what the list says next.
            set labels [dict getdef $Labels [list $accountJid v2] {}]
            set own [tacky::omemo::device_id $H]
            dict unset labels $own
            set mine [$self OwnLabel]
            if {$mine ne "" && $own in $devices} {
                set bytes [encoding convertto utf-8 $mine]
                dict set labels $own [dict create label $mine \
                    labelsig [binary encode base64 [tacky::omemo::sign $H $bytes]]]
            }
        }
        set item [::taco::omemo::deviceListToNode $p $devices $labels]
        $self Publish [tacky::omemo::devices_node $p] current $item $withOptions 0 \
            [mymethod OnDevicelistPublished $p $devices $labels]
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

    # set_device_label -label L: the user's name for this device, persisted in
    # the account's settings ("" goes back to the client's name); the :2
    # list is republished with it.
    tackymethod set_device_label {args} {
        set label [string range [dict getdef $args -label ""] 0 52]
        $client setting set -key omemo.device_label -value $label
        if {$H eq "" || $accountJid eq ""} return
        set key [list $accountJid v2]
        if {![dict exists $Lists $key]} return
        set devices [dict get $Lists $key]
        set own [tacky::omemo::device_id $H]
        if {$own ni $devices} { lappend devices $own }
        $self PublishDevicelist v2 $devices
    }

    # device_label -jid J -device D: the label of that device, verified against
    # the identity key on record for it (the pinned one from a bundle); "" when
    # it has none, when the signature does not verify, or while no key is known
    # yet. This device's own is the one set_device_label keeps (OwnLabel),
    # read from no list, so a host shows it whether or not OMEMO 2 is on.
    tackymethod device_label {args} {
        set jid [dict get $args -jid]
        set device [dict get $args -device]
        if {$H ne "" && $jid eq $accountJid && $device == [tacky::omemo::device_id $H]} {
            return [$self OwnLabel]
        }
        $self DeviceLabel $jid $device
    }

    method DeviceLabel {jid device} {
        if {$H eq ""} { return "" }
        set entry [dict getdef [dict getdef $Labels [list $jid v2] {}] $device {}]
        if {$entry eq ""} { return "" }
        set label [dict get $entry label]
        if {[catch {binary decode base64 -strict [dict get $entry labelsig]} sig]} { return "" }
        set verdict [tacky::omemo::verify_device_label $H $jid $device \
            [encoding convertto utf-8 $label] $sig]
        return [expr {$verdict eq "ok" ? $label : ""}]
    }

    # device -> label for the devices of $jid that have a verified one.
    method DeviceLabels {jid devices} {
        set out [dict create]
        foreach dev $devices {
            set label [$self DeviceLabel $jid $dev]
            if {$label ne ""} { dict set out $dev $label }
        }
        return $out
    }

    # Recorded only on the ack: a failed or unanswered announce stays looking
    # un-announced, so the next +notify or reconnect republishes it.
    method OnDevicelistPublished {p devices labels withOptions stanza} {
        set node [tacky::omemo::devices_node $p]
        if {[xsearch $stanza -get @type] ne "error"} {
            dict set Lists [list $accountJid $p] $devices
            if {$p eq "v2"} {
                dict set Labels [list $accountJid v2] $labels
                # The clients read their own label off the own JID's rows.
                $self EmitTrustList $accountJid
            }
            if {$H ne ""} { tacky::omemo::set_device_list $H $accountJid $p $devices }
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
        $client iq request -type set -payload [j pubsub -ns $::taco::omemo::NS_PUBSUB {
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
            [j pubsub -ns $::taco::omemo::NS_PUBSUB_OWNER { j configure -node $node }] \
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
            [j pubsub -ns $::taco::omemo::NS_PUBSUB_OWNER {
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
        if {$H eq ""} return
        if {$holdList} { dict set ListHeld $p [dict getdef $ListHeld $p 0] }
        set dev [tacky::omemo::device_id $H]
        $client iq request -type get -payload [j pubsub -ns $::taco::omemo::NS_PUBSUB {
            j items -node [tacky::omemo::bundles_node $p $dev] {
                if {$p eq "v2"} { j item -id $dev }
            }
        }] -command [mymethod AfterFetchOwnBundle $Generation $p $holdList]
    }

    method AfterFetchOwnBundle {gen p holdList stanza} {
        if {[$self Stale $gen "own $p bundle"]} return
        if {$H eq ""} return
        set local [tacky::omemo::bundle $H $p]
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
        set server [$self FindBundle $stanza $p [tacky::omemo::device_id $H]]
        if {$server ne "" && ![catch {::taco::omemo::bundleFromNode $server $p} published]
            && [::taco::omemo::sameBundle $published $local]} {
            if {$holdList} { $self ReleaseOwnList $p }
            return
        }
        $self DoPublishBundle $p $local 1 $holdList
    }

    # `bundle` is the dict tackyomemo produced; the element is built here, once
    # per attempt, so a retry without node options republishes the same thing.
    method DoPublishBundle {p bundle {withOptions 1} {holdList 0}} {
        set dev [tacky::omemo::device_id $H]
        set itemId [expr {$p eq "v2" ? $dev : "current"}]
        set item [::taco::omemo::bundleToNode $bundle]
        $self Publish [tacky::omemo::bundles_node $p $dev] $itemId $item $withOptions \
            [expr {$p eq "v2"}] [mymethod OnBundlePublished $p $bundle $holdList]
    }

    method OnBundlePublished {p bundle holdList withOptions stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            if {$H eq ""} return
            if {!$withOptions} {
                $self MakeNodeOpen [tacky::omemo::bundles_node $p [tacky::omemo::device_id $H]]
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
    # it goes out now if one was waiting, built from what the library holds
    # then, so a +notify applied meanwhile is in it.
    method ReleaseOwnList {p} {
        if {![dict exists $ListHeld $p]} return
        set waiting [dict get $ListHeld $p]
        dict unset ListHeld $p
        if {!$waiting || $H eq ""} return
        set own [tacky::omemo::own_device_list $H $p]
        if {[dict get $own needs_publish]} {
            $self PublishDevicelist $p [dict get $own devices]
        }
    }

    # One republish per burst: a run of inbound pre-key messages would
    # otherwise publish the same refilled bundle once per message.
    method SchedulePublishBundle {} {
        if {$RepublishToken ne ""} return
        set RepublishToken [after idle [mymethod FlushPublishBundle]]
    }

    method FlushPublishBundle {} {
        set RepublishToken ""
        foreach p $::taco::omemo::PROFILES { $self PublishBundle $p }
    }

    # Fetch a peer device's bundle and hand it to the library, coalescing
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
                && [dict size $BundleTimers] < $::taco::omemo::MAX_BUNDLE_FETCHES} {
            set BundleQueue [lassign $BundleQueue key]
            $self SendBundleFetch {*}$key
        }
    }

    method SendBundleFetch {jid dev p} {
        set key [list $jid $dev $p]
        dict set BundleTimers $key [after $::taco::omemo::BUNDLE_FETCH_TIMEOUT_MS \
            [mymethod OnBundleFetchTimeout $jid $dev $p]]
        set to [expr {$jid eq $accountJid ? {} : [list -to $jid]}]
        $client iq request -type get {*}$to \
            -payload [j pubsub -ns $::taco::omemo::NS_PUBSUB {
                j items -node [tacky::omemo::bundles_node $p $dev] {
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
        if {$H ne ""} { tacky::omemo::bundle_failed $H $jid $dev $p }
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
        if {$H eq ""} return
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
                set skipped [list]
                if {[catch {
                    set parsed [::taco::omemo::bundleFromNode $bnode $p skipped]
                    if {[llength $skipped]} {
                        jlog warn "OMEMO bundle fetch $jid/$dev ($p): ignoring\
                            [llength $skipped] pre-key(s) with an unusable id\
                            ([join $skipped {, }]); [llength [dict get $parsed prekeys]]\
                            left"
                    }
                    tacky::omemo::set_bundle $H $jid $dev $parsed
                } err opts]} {
                    set ec [dict get $opts -errorcode]
                    if {[lindex $ec 3] eq "UNTRUSTED"} {
                        jlog warn "OMEMO $jid/$dev: identity key changed; device compromised"
                        $self Commit
                        $self OnIdentityChanged $jid $dev
                    } elseif {[lrange $ec 0 1] eq {TACO_OMEMO EMPTY_BUNDLE}} {
                        # Nothing on our side to fix: that device published a
                        # bundle it never filled in. Skipping it is the whole
                        # story, so it does not need a warning.
                        jlog inform "OMEMO bundle fetch $jid/$dev ($p): $err;\
                            skipping the device"
                    } else {
                        jlog warn "OMEMO bundle fetch $jid/$dev ($p): $err"
                        # The bundle is public key material, so it can go in
                        # the log; without it a refusal cannot be diagnosed.
                        # It goes in as the node it is -- the XML stayed in
                        # tacky-xmpp, which is where it belongs.
                        jlog debug "OMEMO bundle fetch $jid/$dev ($p): refused $bnode"
                    }
                } else {
                    set ok 1
                    $self Commit
                    # A device seen for the first time got a trust row.
                    if {[$self Fingerprint $jid $dev] ne $before} { $self EmitTrustList $jid }
                    jlog debug "OMEMO bundle fetch $jid/$dev ($p): ok"
                }
            }
        }
        if {!$ok} { tacky::omemo::bundle_failed $H $jid $dev $p }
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
    # is left out of sends by the library until its bundle is set; these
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
        if {$tries >= $::taco::omemo::PEER_BUNDLE_RECHECKS} return
        dict set PeerGone $key [dict create tries [expr {$tries + 1}] \
            token [after [expr {$::taco::omemo::PEER_BUNDLE_RECHECK_MS << $tries}] \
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
    # the send should wait (TACO_OMEMO_NOT_READY) rather than fail, the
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
        if {$dev == [tacky::omemo::device_id $H]} return
        set key [list $dev $p]
        # A device that has just logged in lists itself before it publishes
        # its bundle: asked again in a few seconds, a few times, before the
        # slow recheck that may take it off the list. Until it is had, it has
        # no key, so the trust list could show it but nobody could trust it.
        set tries [dict getdef $OwnNew $key tries 0]
        if {[dict getdef $OwnNew $key token ""] eq "" && $tries < $::taco::omemo::NEW_OWN_RECHECKS} {
            dict set OwnNew $key [dict create tries [expr {$tries + 1}] \
                token [after [expr {$::taco::omemo::NEW_OWN_RECHECK_MS << $tries}] \
                    [mymethod RecheckNewOwn $dev $p]]]
        }
        if {![dict exists $OwnGone $key]} {
            dict set OwnGone $key [after $::taco::omemo::STALE_OWN_RECHECK_MS \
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
        if {$H eq ""} return
        dict for {p pruned} $OwnPruned {
            set key [list $accountJid $p]
            if {![dict exists $Lists $key]} continue
            set devices [lmap d [dict get $Lists $key] {
                if {$d in $pruned} continue
                set d
            }]
            if {$devices eq [dict get $Lists $key]} continue
            # The server's list may not have this device yet (its republish
            # is in flight): what goes out has it, as that republish's has.
            set own [tacky::omemo::device_id $H]
            if {$own ni $devices} { lappend devices $own }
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
    #   - first_seen: when this device first had its row, or, for a row
    #     from before the library kept times, when it was first asked
    #     after the upgrade (note_seen, here): an upgrade or a fresh
    #     install watches OWN_IDLE_DAYS before it judges anyone, and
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
        if {[catch {tacky::omemo::note_seen $H $accountJid $now} n]} {
            jlog warn "OMEMO note_seen: $n"
            return
        }
        if {$n > 0} { $self Commit }
        # The window counts the time this device watched, not the time it was
        # away (NoteWatching): back after 90 days offline it would otherwise
        # take off our lists every other device that was in use meanwhile,
        # before the archive could show it. With no record of when it last
        # watched (the first start of a build that keeps one) nothing is
        # judged this connection.
        if {$AwayFor < 0} return
        $self StoreWatched
        set cutoff [expr {$now - $AwayFor - $::taco::omemo::OWN_IDLE_DAYS * 86400}]
        set rows [dict create]
        foreach row [tacky::omemo::peer_devices $H $accountJid] {
            dict set rows [dict get $row device] $row
        }
        set pruned [$self IdlePrunedAt]
        set own [tacky::omemo::device_id $H]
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
            catch {$store commit [list [::tacky::storage::op_module_put_text $accountId \
                $::taco::omemo::OWN_MODULE idle $pruned]]}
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
        if {[catch {$store module_get_text $accountId $::taco::omemo::OWN_MODULE watched} at]
                || ![string is wide -strict $at] || $at <= 0} {
            set AwayFor -1
        } else {
            set AwayFor [expr {max(0, $now - $at)}]
        }
        $self StoreWatched
    }

    method StoreWatched {} {
        catch {$store commit [list [::tacky::storage::op_module_put_text $accountId \
            $::taco::omemo::OWN_MODULE watched [clock seconds]]]}
    }

    # device -> when PruneIdleOwn last took it off our lists (unix seconds).
    method IdlePrunedAt {} {
        if {[catch {$store module_get_text $accountId $::taco::omemo::OWN_MODULE idle} v]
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
                set found [xsearch $item bundle -ns [::taco::omemo::ns $p]]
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
    # Trust
    # =====================================================================

    # The profiles a device of $jid is proven to speak (tacky_omemo.h,
    # ao_peer_device.proven): sticky, and what the downgrade rule reads.
    method Proven {jid dev} {
        foreach row [tacky::omemo::peer_devices $H $jid] {
            if {[dict get $row device] == $dev} { return [dict get $row proven] }
        }
        return {}
    }

    method Fingerprint {jid dev} {
        foreach row [tacky::omemo::peer_devices $H $jid] {
            if {[dict get $row device] == $dev} { return [dict get $row fingerprint] }
        }
        return ""
    }

    # The library flipped a device to compromised: surface it. The state is
    # sticky until accept_identity.
    method OnIdentityChanged {jid dev} {
        set newFp ""
        foreach row [tacky::omemo::peer_devices $H $jid] {
            if {[dict get $row device] == $dev} { set newFp [dict get $row new_fingerprint] }
        }
        $client emit omemo <FingerprintChanged> -jid $jid -device $dev -fingerprint $newFp
        $client emit omemo <TrustChanged> -jid $jid -device $dev -state compromised
        $self EmitTrustList $jid
    }

    # A peer's list, and the list of each room it reads, which holds its
    # rows too.
    method EmitTrustList {jid} {
        $client emit omemo <TrustList> -jid $jid -trustList [$self trust_list -jid $jid]
        dict for {room st} $Rooms {
            if {[dict exists $st members $jid]} {
                $client emit omemo <TrustList> -jid $room -trustList [$self trust_list -jid $room]
            }
        }
    }

    # =====================================================================
    # Outgoing
    # =====================================================================

    # Produce an <encrypted/> node for a message to $chatJid, or raise:
    #   TACO_OMEMO_NOT_READY  a device list or bundle is being fetched; the
    #                         caller keeps the row pending and retries on
    #                         omemo:<SessionReady> / <DevicelistResolved> /
    #                         <SelfReady>.
    #   TACO_OMEMO_TERMINAL   no fetch would help; the send has failed.
    # Never partial: the library encrypts to every usable device or to none,
    # since a device left out of the header gets a message it can never read.
    # `extra` are nodes to carry inside the envelope beside the body -- a
    # XEP-0447 share with its XEP-0448 key, a <replace/> or <reply/> pointer
    # -- and reach the peer only under the :2 profile, which has an envelope;
    # the legacy profile encrypts the body text alone and they are left out,
    # since nothing could read them (message.tcl's BuildMessageStanza then
    # puts the pointers beside the ciphertext, the legacy convention).
    # A room's chat (room@service?join) goes to EncryptRoom, which chooses the
    # members and the profile; the envelope's <to/> is then the room's bare
    # JID (XEP-0384 §5.7).
    method encrypt {chatJid plaintext {extra {}}} {
        if {[string match {*\?join} $chatJid]} {
            set room [::taco::omemo::roomOf $chatJid]
            set r [$self EncryptRoom $room encrypt [mymethod PlaintextFor $room $plaintext $extra]]
        } else {
            set r [$self EncryptWith $chatJid encrypt [mymethod PlaintextFor $chatJid $plaintext $extra]]
        }
        return [::taco::omemo::encToNode [dict get $r enc]]
    }
    method PlaintextFor {chatJid plaintext extra p} { $self Plaintext $p $plaintext $extra $chatJid }

    # The <encrypted/> nodes of a message to $chatJid, in the order they go
    # on the wire: for a room the one element EncryptRoom makes, for a 1:1
    # chat the double envelope (EncryptDual) -- the legacy element first when
    # there is one, then the :2 one. Raises as `encrypt` does. `extra` goes
    # inside the :2 envelope only (see `encrypt`).
    method encrypt_message {chatJid plaintext {extra {}}} {
        if {[string match {*\?join} $chatJid]} {
            return [list [$self encrypt $chatJid $plaintext $extra]]
        }
        # :2 off (V2_ENABLED): there is no other half to pair it with, and the
        # one element is legacy, as `encrypt` makes it.
        if {"v2" ni $::taco::omemo::PROFILES} {
            return [list [$self encrypt $chatJid $plaintext $extra]]
        }
        set r [$self EncryptDual $chatJid $plaintext $extra]
        set out {}
        foreach p {legacy v2} {
            if {[dict size [dict get $r $p]]} {
                lappend out [::taco::omemo::encToNode [dict get $r $p enc]]
            }
        }
        return $out
    }

    # A 1:1 message under both profiles by the old stack's rules
    # (reports/OMEMO_issues.md §5; the library's ao_account_encrypt_dual):
    # the :2 element for every usable device on the :2 lists, the peer's and
    # ours, this device among them; the legacy one for the devices on a
    # legacy list alone, and only when there is such a device. A device on
    # both lists is left out of the legacy one whatever its :2 trust, so an
    # untrusted :2 device is not sent legacy instead, and a peer's device
    # proven to speak :2 never gets legacy (the downgrade rule). Both
    # halves are ready or neither is sent: a missing list or bundle under
    # either profile is fetched and holds the message (TACO_OMEMO_NOT_READY)
    # before any ratchet moves, and a peer reached under neither is
    # TACO_OMEMO_TERMINAL -- {TACO_OMEMO_TERMINAL DOWNGRADE} when the
    # downgrade rule is why. Returns the library's dict (v2, legacy).
    method EncryptDual {chatJid plaintext extra} {
        if {$H eq ""} {
            return -code error -errorcode TACO_OMEMO_NOT_READY \
                "OMEMO account not initialised yet"
        }
        foreach p $::taco::omemo::PROFILES {
            if {![tacky::omemo::has_device_list $H $accountJid $p]} {
                $self FetchDevicelist $accountJid $p [list apply {args {}}]
                return -code error -errorcode TACO_OMEMO_NOT_READY \
                    "own $p device list not fetched yet"
            }
        }
        # Both of the peer's lists known, and some device on one of them.
        set ps [$self ProfilesFor $chatJid]
        set r [tacky::omemo::encrypt_dual $H [list $chatJid] \
            [$self Plaintext v2 $plaintext $extra $chatJid] [$self Plaintext legacy $plaintext]]
        # The session with oneself, built by this send, spent one of our own
        # pre-keys (tacky_omemo.h, ao_encrypt_result.bundle_changed): the
        # bundle that offers it goes out again, whatever became of the
        # message, since the key is spent either way.
        if {[dict getdef $r bundle_changed 0]} { $self SchedulePublishBundle }
        switch -- [dict get $r status] {
            ok {
                $self Commit
                jlog debug "OMEMO encrypt -> $chatJid: [llength [dict getdef $r v2 recipients {}]]\
                    device(s) under v2, [llength [dict getdef $r legacy recipients {}]] under legacy"
                return $r
            }
            not_ready {
                foreach entry [dict get $r missing_device_lists] {
                    lassign $entry jid p
                    $self FetchDevicelist $jid $p [list apply {args {}}]
                }
                foreach entry [dict get $r missing_bundles] {
                    lassign $entry jid dev p
                    $self FetchBundle $jid $dev $p [list apply {args {}}] 1
                }
                jlog debug "OMEMO encrypt -> $chatJid: not ready\
                    ([llength [dict get $r missing_bundles]] bundle(s),\
                     [llength [dict get $r missing_device_lists]] list(s) to fetch)"
                return -code error -errorcode TACO_OMEMO_NOT_READY \
                    "fetching keys for $chatJid"
            }
        }
        # Sessions a retry would start were started: keep them.
        $self Commit
        if {[$self RefetchForSend $chatJid $ps]} {
            return -code error -errorcode TACO_OMEMO_NOT_READY \
                "fetching keys for $chatJid again"
        }
        set downgraded [dict get $r downgraded]
        if {[llength $downgraded]} {
            jlog warn "OMEMO $chatJid: not falling back to OMEMO 0.3 for\
                [join [lmap a $downgraded {join $a /}] {, }]: proven to speak\
                OMEMO 2, whose keys are missing"
            $self EmitTrustList $chatJid
            return -code error -errorcode {TACO_OMEMO_TERMINAL DOWNGRADE} \
                "no usable recipients for $chatJid: its OMEMO 2 keys are missing\
                 and its devices are not sent OMEMO 0.3 in their place"
        }
        return -code error -errorcode TACO_OMEMO_TERMINAL \
            "no usable recipients for $chatJid"
    }

    # The one encrypt loop, for a message and for a key transport: the
    # profiles ProfilesFor offers, best first, each tried until one reaches
    # someone. `not_ready` fetches and raises; `no_recipients` goes on to
    # the next profile -- a :2 list whose every bundle failed (a device on
    # an older client that lists itself there, or a server that serves the
    # list and withholds the bundles) falls back to legacy, where the
    # library leaves out every device proven to speak :2 (the downgrade
    # rule), so what falls back is only what never showed it speaks :2.
    # $call is `encrypt` or `key_transport_encrypt`; $what is a command
    # prefix giving the call's last argument for a profile (the plaintext
    # for encrypt, the key length for a key transport), as {*}$what $p.
    # $only, when given, is the one profile to use (encrypt_item: :2).
    method EncryptWith {chatJid call what {only ""}} {
        if {$H eq ""} {
            return -code error -errorcode TACO_OMEMO_NOT_READY \
                "OMEMO account not initialised yet"
        }
        set downgraded {}
        set ps [$self ProfilesFor $chatJid]
        if {$only ne ""} {
            if {$only ni $ps} {
                return -code error -errorcode TACO_OMEMO_TERMINAL \
                    "no devices on $chatJid's $only device list"
            }
            set ps [list $only]
        }
        foreach p $ps {
            if {![tacky::omemo::has_device_list $H $accountJid $p]} {
                $self FetchDevicelist $accountJid $p [list apply {args {}}]
                return -code error -errorcode TACO_OMEMO_NOT_READY \
                    "own $p device list not fetched yet"
            }
            # With the downgrade rule lifted (:2 off) a device proven to speak
            # :2 is sent legacy like any other.
            set flags [expr {$p eq "legacy" && ![::taco::omemo::downgradeRule]
                ? "lift_downgrade" : ""}]
            set r [tacky::omemo::$call $H $p [list $chatJid] [{*}$what $p] {*}$flags]
            if {[dict getdef $r bundle_changed 0]} { $self SchedulePublishBundle }
            foreach addr [dict getdef $r downgraded {}] {
                if {$addr ni $downgraded} { lappend downgraded $addr }
            }
            switch -- [dict get $r status] {
                ok {
                    $self Commit
                    jlog debug "OMEMO $call $p -> $chatJid: [llength [dict get $r recipients]] device(s)"
                    dict set r profile $p
                    return $r
                }
                not_ready {
                    foreach jid [dict get $r missing_device_lists] {
                        $self FetchDevicelist $jid $p [list apply {args {}}]
                    }
                    foreach addr [dict get $r missing_bundles] {
                        lassign $addr jid dev
                        $self FetchBundle $jid $dev $p [list apply {args {}}] 1
                    }
                    jlog debug "OMEMO $call $p -> $chatJid: not ready\
                        ([llength [dict get $r missing_bundles]] bundle(s),\
                         [llength [dict get $r missing_device_lists]] list(s) to fetch)"
                    return -code error -errorcode TACO_OMEMO_NOT_READY \
                        "fetching keys for $chatJid"
                }
                no_recipients {
                    jlog debug "OMEMO $call $p -> $chatJid: no usable recipients"
                }
            }
        }
        # No one, perhaps only because a device had not published its
        # bundle when we asked: ask once more before giving up.
        if {[$self RefetchForSend $chatJid $ps]} {
            return -code error -errorcode TACO_OMEMO_NOT_READY \
                "fetching keys for $chatJid again"
        }
        if {[llength $downgraded]} {
            # Fail closed, and say so where the user looks: the rows now
            # read `downgrade`.
            jlog warn "OMEMO $chatJid: not falling back to OMEMO 0.3 for\
                [join [lmap a $downgraded {join $a /}] {, }]: proven to speak\
                OMEMO 2, whose keys are missing"
            $self EmitTrustList $chatJid
            return -code error -errorcode {TACO_OMEMO_TERMINAL DOWNGRADE} \
                "no usable recipients for $chatJid: its OMEMO 2 keys are missing\
                 and its devices are not sent OMEMO 0.3 in their place"
        }
        return -code error -errorcode TACO_OMEMO_TERMINAL \
            "no usable recipients for $chatJid"
    }

    # A key-transport message for $peerBare's devices (XEP-0396, JET over
    # OMEMO): an <encrypted/> with no payload whose wrapped key is a fresh
    # $keyLen-byte file key. Returns {enc NODE key K iv V}: the node goes in
    # the Jingle <security/>, K and V seal the file (tacky::omemo::media_encrypt_with).
    # Readiness and the choice of profile are `encrypt`'s -- the same
    # fetches, the same TACO_OMEMO_NOT_READY, :2 first. Under legacy the IV
    # is the header's <iv/>, as XEP-0396 has it; OMEMO 2's element has no
    # <iv/>, so there the IV is wrapped after the key (tacky_omemo.h,
    # ao_account_key_transport) -- this library's convention, since XEP-0396
    # predates :2 and no other JET client speaks it.
    method keyTransport {peerBare {keyLen 16}} {
        set peerBare [jid bare $peerBare]
        set r [$self EncryptWith $peerBare key_transport_encrypt \
            [list apply {{keyLen p} {return $keyLen}} $keyLen]]
        return [dict create enc [::taco::omemo::encToNode [dict get $r enc]] \
            key [dict get $r key] iv [dict get $r iv]]
    }

    # The inverse, on a peer's <security/>: the key-transport <encrypted/> is
    # opened with the rules a message gets (DoDecrypt: same session, same
    # trust decisions, records committed), and the transported key and the
    # header's IV come back with the sealing device and its trust. Returns
    # {status ok key K iv V device D trust T fingerprint F}, or {status S
    # reason R device D ...} for one that would not open: not_for_us (no key
    # for this device, a session ping for another), untrusted, duplicate,
    # no_session/crypto (which DoDecrypt does not heal for a key transport,
    # see there), not_ready, refused (malformed).
    method openKeyTransport {encNode peerJid} {
        set peer [jid bare $peerJid]
        if {$H eq ""} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0 $accountJid]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        lassign $r kind key fp p dev kept reason
        if {$kind eq "plaintext"} {
            return [dict create status refused \
                reason "a message with a body, not a key transport" device $dev fingerprint $fp]
        }
        if {$kind ne "keytransport" || $key eq ""} {
            # DoDecrypt folds every status of a payload-less element into
            # `keytransport` with an empty key (not_for_us, no_session,
            # crypto: nothing to show, nothing to heal); the library's own
            # word, kept in KtStatus, is what the caller wants to know.
            set reason [expr {$KtStatus ne "" ? $KtStatus : $kind}]
            return [dict create status $reason reason $reason device $dev fingerprint $fp]
        }
        if {$p eq "v2"} {
            # key || IV, the key 16 or 32 bytes (keyTransport): a heal's or a
            # heartbeat's 48 bytes of nothing are neither.
            set n [string length $key]
            if {$n != 28 && $n != 44} {
                return [dict create status not_a_file_key \
                    reason "a key transport, not one carrying a file key" device $dev fingerprint $fp]
            }
            set iv [string range $key end-11 end]
            set key [string range $key 0 end-12]
        } else {
            set iv [dict get [::taco::omemo::encFromNode $encNode] iv]
        }
        return [dict create status ok key $key iv $iv device $dev fingerprint $fp \
            trust [$self trustOf $peer $dev]]
    }

    # Whether OMEMO can protect something for $peerJid right now: the
    # extension is real, the identity is loaded, and the chat has not been
    # switched off. taco_calls asks this before it announces its device in a
    # JMI message, since announcing one promises to open what comes back.
    method usable {peerJid} {
        return [expr {$HaveExtension && $H ne "" && [$self IsEnabled $peerJid]}]
    }

    # Whether a call with $peerJid, whose client announced an OMEMO device in
    # its JMI message, is sealed: as `usable`, except that the default does
    # not turn it off. The announcement is the peer saying it has OMEMO, so
    # a device list the server withholds (the default's "no", IsEnabled) is
    # not taken over it: the call fails closed rather than going out in the
    # clear. Only the user's switch turns it off.
    method usableAnnounced {peerJid} {
        if {!$HaveExtension || $H eq ""} { return 0 }
        set v [$self ExplicitChoice $peerJid]
        if {$v ne ""} { return $v }
        return 1
    }

    # The trust the library holds for one device of a peer, or "" for one it
    # has never seen.
    method trustOf {peerJid dev} {
        if {$H eq "" || [catch {tacky::omemo::trust $H [jid bare $peerJid] $dev} t]} {
            return ""
        }
        return $t
    }

    # An <encrypted/> carried by something other than a <message/> -- the
    # DTLS fingerprint of a call, in taco_calls -- opened with the rules a
    # message gets: the same session, the same trust decisions, the same heal
    # for a session the peer could not reach. The result names the sealing
    # device and its trust, which is what a "verified" badge is made of.
    method decryptElement {encNode peerJid} {
        set peer [jid bare $peerJid]
        if {$H eq ""} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0 $accountJid]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        lassign $r kind body fp p dev kept why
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
    # $targetJid would carry -- the same devices (theirs and ours; for our
    # own bare JID our own, this one among them through the session with
    # oneself), the same trust, the same fetches -- whose XEP-0420 envelope
    # holds $payloadNode as its <content/> (no <body/>), <to/> the target,
    # <from/> us, <time/> now, padded as a message is. Wrapped in
    # <encrypted xmlns='urn:xmpp:pte:0' by='<our bare JID>'
    # type='urn:xmpp:omemo:2'/>. Raises as `encrypt` does
    # (TACO_OMEMO_NOT_READY: keys are being fetched, try again on
    # omemo:<SessionReady> / <DevicelistResolved> / <SelfReady>;
    # TACO_OMEMO_TERMINAL: no one to encrypt to), and {TACO_OMEMO_TERMINAL
    # V2_OFF} while OMEMO 2 is switched off (V2_ENABLED): an item is never
    # sent under OMEMO 0.3, which has no envelope to hold it.
    method encrypt_item {targetJid payloadNode} {
        if {"v2" ni $::taco::omemo::PROFILES} {
            return -code error -errorcode {TACO_OMEMO_TERMINAL V2_OFF} \
                "a PTE item is encrypted with OMEMO 2 only, and OMEMO 2 is switched off"
        }
        set target [jid bare $targetJid]
        set r [$self EncryptWith $target encrypt \
            [list apply {{self target payload p} {
                $self Plaintext $p "" [list $payload] $target 0
            }} $self $target $payloadNode] v2]
        return [::taco::pte::wrap [jid bare $accountJid] $::taco::pte::OMEMO2 \
            [::taco::omemo::encToNode [dict get $r enc]]]
    }

    # The payload node of a PTE item under OMEMO 2 that $fromJid published
    # (the pubsub service's owner: a contact's PEP, or ours), opened with
    # the rules a message from $fromJid gets (DoDecrypt: the session, trust,
    # heal and heartbeat, records committed) and its envelope's affixes
    # checked (<from/> $fromJid; <to/> us, or for an item of ours anyone).
    # `by` must name $fromJid. One-shot by nature: the ratchet consumes the
    # message key, so the same item opens once on each device and a second
    # open is {TACO_PTE duplicate} -- a reader keeps what it read, as
    # XEP-0477 §4 says; state a device reads again at every connect belongs
    # under chatsync's sealed mechanism instead. Errors: {TACO_PTE
    # MALFORMED|TYPE|BY} for the wrapper, TACO_OMEMO_NOT_READY with no
    # identity yet, {TACO_OMEMO_TERMINAL V2_OFF}, and {TACO_PTE <status>}
    # with the reason when the element does not open (not_for_us, crypto,
    # untrusted, sce, duplicate, refused, ...).
    method decrypt_item {pteNode fromJid} {
        set w [::taco::pte::unwrap $pteNode]
        if {[dict get $w type] ne $::taco::pte::OMEMO2} {
            return -code error -errorcode {TACO_PTE TYPE} "not an OMEMO 2 PTE item"
        }
        set peer [jid norm [jid bare $fromJid]]
        if {[catch {jid norm [dict get $w by]} by] || $by ne $peer} {
            return -code error -errorcode {TACO_PTE BY} "the item names another publisher"
        }
        set enc [dict get $w inner]
        if {[::taco::omemo::profileOf $enc] ne "v2"} {
            return -code error -errorcode {TACO_PTE MALFORMED} "no OMEMO 2 <encrypted/> inside"
        }
        if {"v2" ni $::taco::omemo::PROFILES} {
            return -code error -errorcode {TACO_OMEMO_TERMINAL V2_OFF} \
                "OMEMO 2 is switched off"
        }
        if {$H eq ""} {
            return -code error -errorcode TACO_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        set me [jid norm $accountJid]
        set r [$self DoDecrypt $enc $peer 0 [expr {$peer eq $me ? "" : $me}]]
        if {$r eq ""} {
            return -code error -errorcode {TACO_PTE refused} "<encrypted/> refused"
        }
        lassign $r kind body fp p dev kept reason
        if {$kind ne "plaintext"} {
            set why [expr {$reason ne "" ? $reason : $kind}]
            return -code error -errorcode [list TACO_PTE $why] "the item does not open here: $why"
        }
        if {$body ne "" || [llength $kept] != 1} {
            return -code error -errorcode {TACO_PTE MALFORMED} "the envelope holds no single payload"
        }
        return [lindex $kept 0]
    }

    # The generations a message to $chatJid may go out under, best first:
    # each profile the peer lists a device under, in PROFILES order. Both
    # lists are waited for (a list still unknown is fetched, and the send
    # held): deciding on the legacy list alone while the :2 one is in flight
    # would choose legacy for a peer that speaks :2.
    method ProfilesFor {chatJid} {
        set unknown [list]
        set out [list]
        foreach p $::taco::omemo::PROFILES {
            if {![tacky::omemo::has_device_list $H $chatJid $p]} {
                lappend unknown $p
                $self FetchDevicelist $chatJid $p [list apply {args {}}]
                continue
            }
            if {[llength [dict getdef $Lists [list $chatJid $p] {}]]} { lappend out $p }
        }
        if {[llength $unknown]} {
            return -code error -errorcode TACO_OMEMO_NOT_READY \
                "device list fetch in flight for $chatJid ($unknown)"
        }
        if {![llength $out]} {
            # The library still refuses a legacy key to a device proven to
            # speak :2, but with nothing listed there is nothing to try.
            return -code error -errorcode TACO_OMEMO_TERMINAL \
                "no devices on $chatJid's device lists"
        }
        return $out
    }

    # The bytes the library encrypts. Legacy encrypts the body text; :2
    # encrypts a XEP-0420 envelope: <rpad/> hides the body length, and the
    # affixes bind the message to its conversation -- <from/> our bare JID
    # (XEP-0384 wants the bare one; the full JID, which this sent until
    # 2026-09-30, says which resource wrote it, which is not the envelope's
    # business), <to/> the bare JID it is for, <time/> when. The ratchet
    # vouches for all three, so a receiver can tell a message replayed into
    # another conversation from one written for it (CheckAffixes).
    #
    # The padding is the old stack's (reports/OMEMO_issues.md §9): the
    # envelope is filled to at least SCE_PAD_MIN bytes and then by 0 to
    # SCE_PAD_RANDOM random bytes more, so a short message's length says
    # nothing and a long one's says little.
    #
    # $withBody 0 leaves the <body/> out: a PTE item's envelope (encrypt_item)
    # carries the item's payload in <content/> and nothing else.
    method Plaintext {p plaintext {extra {}} {to ""} {withBody 1}} {
        if {$p ne "v2"} { return [encoding convertto utf-8 $plaintext] }
        set env [j envelope -ns $::taco::omemo::NS_SCE {
            j content {
                if {$withBody} { j body -ns $::taco::omemo::NS_CLIENT -body $plaintext }
                foreach n $extra { j #as-is $n }
            }
            j rpad
            j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            if {$to ne ""} { j to -jid [jid bare $to] }
            j from -jid [jid bare [$client cget -jid]]
        }]
        # The envelope's length with an empty <rpad/>, then the padding that
        # brings it to the minimum and past it by a random amount, drawn by
        # rejection so that every amount is as likely.
        set unpadded [string length [encoding convertto utf-8 [::taco::omemo::envelopeToText $env]]]
        while 1 {
            binary scan [tacky::omemo::random 1] cu r
            if {$r <= $::taco::omemo::SCE_PAD_RANDOM} break
        }
        set n [expr {max(0, $::taco::omemo::SCE_PAD_MIN - $unpadded) + $r}]
        # Base64 of random bytes cut to length: text any parser takes as is.
        set pad [string range [binary encode base64 [tacky::omemo::random [expr {$n * 3 / 4 + 3}]]] 0 $n-1]
        dict set env children [lmap c [dict get $env children] {
            if {[dict get $c tag] eq "rpad"} { dict set c body $pad }
            set c
        }]
        return [encoding convertto utf-8 [::taco::omemo::envelopeToText $env]]
    }

    # Inverse of Plaintext: {body otherContentChildren affixes}, the affixes
    # a dict of what the envelope said: from, to (bare JIDs, "" when absent),
    # time (the stamp as sent).
    method Unpack {p bytes} {
        set text [encoding convertfrom utf-8 $bytes]
        if {$p ne "v2"} {
            # Conversations-style privacy padding is trailing whitespace.
            return [list [string trimright $text " \t"] {} {}]
        }
        set env [::taco::omemo::envelopeFromText $text]
        if {[dict get $env tag] ne "envelope" || [dict get $env ns] ne $::taco::omemo::NS_SCE} {
            error "not an SCE envelope"
        }
        set body ""
        set kept [list]
        foreach c [xsearch $env content *] {
            if {[dict get $c tag] eq "body"} { set body [dict get $c body]; continue }
            lappend kept $c
        }
        set affixes [dict create from "" to "" time "" has_from 0 has_time 0]
        foreach c [dict get $env children] {
            if {[dict get $c ns] ni [list $::taco::omemo::NS_SCE ""]} continue
            switch -- [dict get $c tag] {
                from {
                    dict set affixes has_from 1
                    dict set affixes from [xsearch $c -get @jid]
                }
                to   { dict set affixes to [xsearch $c -get @jid] }
                time {
                    dict set affixes has_time 1
                    dict set affixes time [xsearch $c -get @stamp]
                }
            }
        }
        return [list $body $kept $affixes]
    }

    # Whether an envelope's affixes agree with the stanza that carried it:
    # "" when they do, else what disagrees. XEP-0420's point is that the
    # envelope, which the ratchet authenticates, says who wrote it, for whom
    # and when; the outer stanza is the server's to write. So:
    #   <from/>  required (XEP-0384), and its bare JID is the sender's --
    #            the outer from, which the server vouches for; a message
    #            another account wrote cannot be passed off as this one's.
    #   <to/>    when present, the bare JID it was sent to: ours for a
    #            message to us, the peer's for one of our own sent from
    #            another device (a sent carbon, the archive). A message
    #            written for someone else and delivered to us -- or one of
    #            ours to another chat, replayed into this one -- stops here.
    #   <time/>  when present, a XEP-0082 stamp, and not more than a day
    #            ahead of this clock. It cannot be too old: archives and
    #            offline storage deliver old messages, and the ratchet
    #            already refuses a replayed one.
    method CheckAffixes {affixes peerJid expectTo} {
        if {![dict get $affixes has_from] || [dict get $affixes from] eq ""} {
            return "no <from/>"
        }
        if {[catch {jid bare [dict get $affixes from]} from] || [jid norm $from] ne [jid norm $peerJid]} {
            return "<from/> [dict get $affixes from] is not $peerJid"
        }
        set to [dict get $affixes to]
        if {$to ne "" && $expectTo ne ""} {
            if {[catch {jid bare $to} tb] || [jid norm $tb] ne [jid norm $expectTo]} {
                return "<to/> $to is not $expectTo"
            }
        }
        if {[dict get $affixes has_time]} {
            set when [::taco::omemo::parseStamp [dict get $affixes time]]
            if {$when eq ""} { return "<time/> [dict get $affixes time] is no timestamp" }
            if {$when > [clock seconds] + 86400} {
                return "<time/> [dict get $affixes time] is more than a day ahead"
            }
        }
        return ""
    }

    # The bare JID an envelope's <to/> must name, given the stanza that
    # carried it: ours for a message from someone else; for one from
    # ourselves (a sent carbon, our own archive) the stanza's own @to.
    method ExpectedTo {stanza peerJid} {
        if {$peerJid ne $accountJid} { return $accountJid }
        set to [xsearch $stanza -get @to]
        if {$to eq "" || [catch {jid bare $to} bare]} { return $accountJid }
        return $bare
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
            set p [::taco::omemo::profileOf $n]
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
        # :2 off (V2_ENABLED): the legacy one is the one we read; a :2 one
        # alone is still returned, the message is still sealed, and DoDecrypt
        # answers it as not for this device.
        if {"v2" ni $::taco::omemo::PROFILES} { return $legacy }
        if {[catch {::taco::omemo::encFromNode $v2} enc]
                || ![string is integer -strict [dict get $enc sender_device]]
                || [$self KeyedForUs $enc]} {
            return $v2
        }
        if {![catch {::taco::omemo::encFromNode $legacy} enc] && [$self KeyedForUs $enc]} {
            return $legacy
        }
        return $v2
    }

    # Whether a parsed <encrypted/> (encFromNode) carries a key for this
    # device: under :2 in the group for our bare JID, under legacy anywhere.
    method KeyedForUs {enc} {
        if {$H eq ""} { return 0 }
        set me [tacky::omemo::device_id $H]
        set v2 [expr {[dict get $enc profile] eq "v2"}]
        foreach k [dict get $enc keys] {
            if {[dict get $k device] ne $me} continue
            if {$v2 && [catch {jid norm [dict get $k jid]} to]} continue
            if {!$v2 || $to eq [jid norm $accountJid]} { return 1 }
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
        foreach e [xsearch $stanza encryption -ns $::taco::omemo::NS_EME] {
            set ns [xsearch $e -get @namespace]
            set name [xsearch $e -get @name]
            if {$ns ne ""} break
        }
        if {$ns eq ""} {
            dict for {pns tag} $::taco::omemo::ENCRYPTED_PAYLOADS {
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
            dict for {pns tag} $::taco::omemo::ENCRYPTED_PAYLOADS {
                if {[llength [xsearch $stanza $tag -ns $pns]]} { set payload 1 }
            }
            if {!$payload} { return "" }
        }
        if {[dict exists $::taco::omemo::EME_NAMES $ns]} {
            set name [dict get $::taco::omemo::EME_NAMES $ns]
        } elseif {$name eq ""} {
            set name $ns
        }
        return [list $ns $name]
    }

    # The message the chat gets for one it cannot read: its routing and
    # server-side children, and in place of the sender's fallback body a
    # notice naming the method. `unreadable` on the node dict (never
    # serialised, like `decrypted`) is what taco_message stores as the
    # row's `encryption`: `unreadable:<namespace>`.
    method SynthesiseUnreadable {origStanza ns name} {
        set children [list [dict create tag body tail {} children {} ns {} attrs {} \
            body "\[$name\] This message is encrypted with $name, which this client cannot read."]]
        foreach c [dict get $origStanza children] {
            if {[::taco::omemo::inTable $::taco::omemo::SERVER_SIDE $c]
                    || [::taco::omemo::inTable $::taco::omemo::PEER_SIGNALS $c]} {
                lappend children $c
            }
        }
        return [dict create tag message body {} tail {} children $children \
            ns [dict get $origStanza ns] attrs [dict get $origStanza attrs] \
            unreadable unreadable:$ns]
    }

    # Called from client.tcl's message chain. Returns 1 if the stanza was
    # OMEMO (claimed). The decrypt path synthesises a plaintext <message/> and
    # hands it straight to taco_message, not back into the chain.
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
        if {![string is integer -strict $sid] || $sid <= 0} {
            jlog warn "OMEMO drop: invalid sid '$sid'" -stanza $stanza
            return 1
        }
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
        if {$H eq ""} {
            # No identity (a new account still reading its lists, a build
            # without the library): nothing can be keyed for a device that
            # has published no keys. The chat gets the placeholder, not
            # silence.
            jlog warn "OMEMO: no identity yet; message not for this device" -stanza $stanza
            lassign [Failed not_for_us "" [::taco::omemo::profileOf $encNode] $sid] \
                kind body fp p dev kept reason
            $client emit omemo <DecryptFailed> -jid $peerJid -device $dev \
                -reason $reason -text $body
            $client message OnMessage [$self SynthesisePlain $stanza $body "" $p]
            return 1
        }
        if {$room ne ""} {
            set peerJid [$self PmSender $room $stanza 0]
            if {$peerJid eq ""} {
                lassign [Failed unknown_sender "" [::taco::omemo::profileOf $encNode] $sid] \
                    kind body fp p dev kept reason
                $client emit omemo <DecryptFailed> -jid $from -device $dev \
                    -reason $reason -text $body -room $room
                $client message OnMessage [$self SynthesisePlain $stanza $body "" $p]
                return 1
            }
        }
        # A server echo of our own stanza carries our own sid. Carbons from
        # our other devices have another sid and are decrypted like a peer's.
        if {$peerJid eq $accountJid && $sid == [tacky::omemo::device_id $H]} {
            jlog debug "OMEMO drop: reflected own stanza (sid=$sid)"
            return 1
        }
        $self DispatchDecrypt $stanza $encNode $peerJid
        return 1
    }

    # When a live message was sent, in unix seconds, as far as we can vouch
    # for it: its <delay/> when the party that may stamp it did (message.tcl's
    # TrustedStamp: our server in the offline flush, the room in its join
    # history, our own account), else 0, which the library takes as now. A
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
        set room [::taco::omemo::roomOf [jid bare $from]]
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
    # the room's JID, and refused every :2 one (its <from/> is the
    # occupant's). An occupant's client encrypts a private message with the
    # sessions of its 1:1 chat with us -- the only devices it knows are
    # ours -- so this reads it with those, as a 1:1 message (the 1:1
    # downgrade rule, our bare JID as the envelope's <to/>); the plaintext
    # still goes to the room/nick chat (message.tcl PeerChat). Sending one
    # is not supported: taco_muc's `pm` writes in the clear.
    method PmSender {room stanza isMam} {
        return [$self RoomSender $room $stanza $isMam]
    }

    # Result shapes of DoDecrypt, as {kind body fingerprint profile device kept reason}:
    #   {}                       malformed wire; silent drop
    #   plaintext                a body to render
    #   decrypt_error            a user-facing placeholder body; `reason` is
    #                            its DECRYPT_FAILED word
    #   keytransport | duplicate | dropped   nothing to show
    method DispatchDecrypt {stanza encNode peerJid} {
        set result [$self DoDecrypt $encNode $peerJid 0 [$self ExpectedTo $stanza $peerJid] "" \
            [$self SentAt $peerJid $stanza]]
        if {$result eq ""} {
            jlog warn "OMEMO drop: malformed <encrypted/>" -stanza $stanza
            return
        }
        lassign $result kind body fp p dev kept reason
        if {$kind in {keytransport duplicate dropped}} {
            jlog debug "OMEMO $kind from $peerJid/$dev"
            return
        }
        if {$kind eq "decrypt_error"} {
            $client emit omemo <DecryptFailed> -jid $peerJid -device $dev \
                -reason $reason -text $body
        }
        $client message OnMessage [$self SynthesisePlain $stanza $body $fp $p $kept]
    }

    # A decrypt_error result for a DECRYPT_FAILED word.
    proc Failed {reason fp p dev} {
        return [list decrypt_error [dict get $::taco::omemo::DECRYPT_FAILED $reason] \
            $fp $p $dev {} $reason]
    }

    # One <encrypted/> through the library, with every side effect: records
    # committed, trust events raised, republish and heal scheduled (or
    # postponed during MAM). See DispatchDecrypt for the result shapes.
    # $room is the room's JID for a message in a group chat ("" for 1:1),
    # whose downgrade rule is the room's (RoomAllowsLegacy). $when is the
    # message's time in unix seconds as we can vouch for it (SentAt), 0 for
    # now: what the library records as the sender device's last activity.
    method DoDecrypt {encNode peerJid isMam {expectTo ""} {room ""} {when 0}} {
        set p [::taco::omemo::profileOf $encNode]
        if {[dict exists $encNode refused]} {
            jlog warn "OMEMO $p from $peerJid: [dict get $encNode refused], refused"
            return {}
        }
        set hasPayload [expr {[xsearch $encNode payload -get body] ne ""}]
        # A profile we do not speak (:2 while V2_ENABLED is off) never
        # reaches the library: we publish no keys under it, so whatever it
        # carries is not for this device, and it is answered as one with no
        # key for us -- a placeholder for a message, nothing for a key
        # transport -- with no heal, heartbeat or trust change.
        if {$p ni $::taco::omemo::PROFILES} {
            set dev [xsearch $encNode header -get @sid]
            jlog debug "OMEMO $p from $peerJid/$dev: not read, OMEMO $p is switched off"
            set KtStatus not_for_us
            if {!$hasPayload} { return [list keytransport "" "" $p $dev {} ""] }
            return [Failed not_for_us "" $p $dev]
        }
        if {[catch {tacky::omemo::decrypt $H $peerJid [::taco::omemo::encFromNode $encNode] $when} d]} {
            jlog warn "OMEMO $p from $peerJid: <encrypted/> refused: $d"
            return {}
        }
        set dev [dict get $d sender_device]
        set fp  [dict get $d sender_fingerprint]
        set status [dict get $d status]
        # For openKeyTransport, which needs the library's word on a
        # payload-less element the outcome table below folds into one kind.
        set KtStatus $status
        # Whatever the outcome, commit: a success consumed ratchet state, and a
        # refusal may have written a trust row.
        $self Commit
        if {[dict get $d trust_changed]} {
            if {[dict get $d sender_trust] eq "compromised"} {
                $self OnIdentityChanged $peerJid $dev
            } else {
                $self EmitTrustList $peerJid
            }
        }
        if {$isMam} { set mamHadOmemo 1 }
        jlog debug "OMEMO $p from $peerJid/$dev: $status[expr {$isMam ? " (mam)" : ""}]"

        # XEP-0384's heartbeat: the library counts the messages read from a
        # device with none sent back, and says when it is time for an empty
        # one. Whatever becomes of this message -- even refused, the ratchet
        # has moved -- the sender's chain wants answering.
        #
        # A key exchange wants the same answer (the library's ack_due,
        # reports/OMEMO_issues.md §8): until the sender reads something of
        # ours, everything it sends repeats the exchange. The old stack
        # answered one with the heartbeat's empty message, under the profile
        # it arrived in, and so does this; one message answers both.
        if {[dict getdef $d heartbeat_due 0] || [dict getdef $d ack_due 0]} {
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
                # The downgrade rule, inbound: a legacy message from a peer's
                # device proven to speak :2 is refused, after the ratchet
                # (so a redelivery is still a silent duplicate, and the
                # ratchet state it consumed is committed) and before anything
                # of it is shown. A device that speaks :2 sends :2 to us --
                # we publish both -- so one that sends legacy was told our :2
                # keys were missing, or is not the device it was. Our own
                # devices are exempt: a legacy chat with a peer that speaks
                # only legacy is read by them as legacy, which is no
                # downgrade anyone chose. In a room it is the room's
                # question (RoomAllowsLegacy): where another member speaks
                # only legacy, a client that speaks both writes the room
                # legacy, and the message is read.
                # With :2 off (downgradeRule) legacy is all we speak, and all
                # such a device can write to us.
                if {$p eq "legacy" && $peerJid ne $accountJid && [::taco::omemo::downgradeRule]
                        && "v2" in [$self Proven $peerJid $dev]
                        && ($room eq "" || ![$self RoomAllowsLegacy $room])} {
                    jlog warn "OMEMO $peerJid/$dev: refused an OMEMO 0.3 message from a device\
                        proven to speak OMEMO 2"
                    set KtStatus downgrade
                    if {[dict get $d is_key_transport]} { return [list dropped "" $fp $p $dev {} downgrade] }
                    return [Failed downgrade $fp $p $dev]
                }
                if {[dict get $d is_key_transport]} {
                    # The body slot carries the transported key: nothing to
                    # show a user, but a JET transfer (openKeyTransport) is
                    # sealed under it. DispatchDecrypt never renders this kind.
                    return [list keytransport [dict get $d key] $fp $p $dev {} ""]
                }
                if {[catch {$self Unpack $p [dict get $d plaintext]} unpacked]} {
                    return [Failed malformed $fp $p $dev]
                }
                lassign $unpacked body kept affixes
                if {$p eq "v2"} {
                    set bad [$self CheckAffixes $affixes $peerJid $expectTo]
                    if {$bad ne ""} {
                        jlog warn "OMEMO v2 from $peerJid/$dev: envelope refused: $bad"
                        return [Failed sce $fp $p $dev]
                    }
                }
                return [list plaintext $body $fp $p $dev $kept ""]
            }
            not_for_us {
                # A key transport for our other devices carries no key for us
                # by design and has nothing to show either way. A payload
                # message without our key means the sender's copy of our list
                # is stale; that is worth a placeholder.
                if {!$hasPayload} { return [list keytransport "" $fp $p $dev {} ""] }
                return [Failed not_for_us $fp $p $dev]
            }
            duplicate {
                return [list duplicate "" $fp $p $dev {} ""]
            }
            payload {
                # The key opened and the ratchet moved on; only the payload
                # failed its tag, so someone altered the message on the way.
                # The session is as good as it was: a heal here would throw
                # it away and spend one of the peer's pre-keys at the say-so
                # of whoever flipped the byte (review 2026-09-29, c M4). What
                # the ratchet did still counts, as for `ok`.
                if {[dict get $d bundle_changed]} {
                    if {$isMam} { set PostponedRepublish 1 } else { $self SchedulePublishBundle }
                }
                if {[dict get $d session_established]} { $self NotifySessionReady $peerJid }
                return [Failed payload $fp $p $dev]
            }
            untrusted {
                # Just detected: say so, the user can act on it. Already
                # blocked (untrusted, or compromised and not accepted): silent,
                # as before -- nothing new to tell.
                if {[dict get $d trust_changed] && $hasPayload} {
                    return [Failed untrusted $fp $p $dev]
                }
                return [list dropped "" $fp $p $dev {} ""]
            }
            no_session -
            crypto {
                # An undecryptable key transport is neither a message nor proof
                # of a session worth healing: healing answers it with another
                # key transport, which our other devices cannot read either, so
                # the heal ping-pongs across the device list. Drop it.
                if {!$hasPayload} { return [list keytransport "" $fp $p $dev {} ""] }
                # isMam 2, a first walk's archive: the session broke before
                # this device could have had it; nothing to repair.
                if {$isMam == 2} {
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

    # A plaintext <message/> in place of the encrypted one. Keeps @from, @to,
    # @type, @id, the outer children XEP-0420 lets stand in the clear (below)
    # -- <stanza-id/> in particular, which messagestore needs to dedup against
    # the MAM replay of the same stanza -- and the envelope's own children.
    # `decrypted` and `sender_fp` live on the node dict and on nothing that is
    # ever serialised, so a peer cannot forge them with an EME marker on
    # cleartext.
    #
    # The rule for the rest is SCE's (XEP-0420, "Elements outside the
    # envelope"): a message's children are either the server's business --
    # routing, archiving, the ids and stamps it assigns -- and travel in the
    # clear, or they are content and travel inside the envelope, where the
    # ratchet vouches for them. This node is what taco_message reads as the
    # sender's word, so an outer child it copied would be trusting the server
    # (or anyone on the path) with exactly what the encryption exists to deny
    # them: a <replace/> pointing the authentic body at another message, an
    # <x oob/> hanging a file on a padlocked bubble, a <fallback/> cutting a
    # span out of the text. Hence the outer stanza is read against the
    # allow-list in `outsideOk` and nothing else; the envelope is read against
    # the server's part of it, since a <stanza-id/> or an <occupant-id/> inside
    # it is the sender's claim about the server, not the server's. What is
    # dropped is named at debug level. The legacy profile's one exception is
    # `LEGACY_OUTSIDE`, explained there.
    method SynthesisePlain {origStanza plaintext fp p {kept {}}} {
        set out [dict create tag message body {} tail {} children {} \
            ns [dict get $origStanza ns] attrs [dict get $origStanza attrs] \
            decrypted 1 sender_fp $fp]
        set bodyChild [dict create tag body body $plaintext tail {} children {} ns {} attrs {}]
        set emeNs [expr {$p eq "" ? [::taco::omemo::ns legacy] : [::taco::omemo::ns $p]}]
        set emeChild [dict create tag encryption body {} tail {} children {} \
            ns $::taco::omemo::NS_EME attrs [dict create namespace $emeNs name OMEMO]]
        set children [list $bodyChild $emeChild]
        set droppedOut {}
        foreach c [dict get $origStanza children] {
            if {[dict get $c tag] in {encrypted body encryption}} continue
            if {[::taco::omemo::outsideOk $c $p]} {
                if {$p eq "legacy" && [dict get $c tag] in {file-sharing reference}} {
                    set c [::taco::omemo::legacyShare $c]
                }
                # Read from the clear, not the envelope: never serialised.
                if {[dict get $c tag] eq "fallback"} { dict set c outside 1 }
                lappend children $c
            } else {
                lappend droppedOut [dict get $c tag]
            }
        }
        # :2 carries the real payload children inside the envelope.
        set droppedIn {}
        foreach c $kept {
            if {[::taco::omemo::serverSide $c]} {
                lappend droppedIn [dict get $c tag]
            } else {
                lappend children $c
            }
        }
        if {[llength $droppedOut]} {
            jlog debug "OMEMO $p: unencrypted <[join $droppedOut {/> <}]/> beside the ciphertext ignored"
        }
        if {[llength $droppedIn]} {
            jlog debug "OMEMO $p: <[join $droppedIn {/> <}]/> inside the envelope ignored: the server's to say"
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
    # skipUnreadable: a new account's first walk (taco_message
    # FirstWalkLive). Its archive predates this device's keys, so a message
    # there with no key for this device (not_for_us) or none its session
    # opens (crypto) never will be read: "" in place of the placeholder, so
    # no row is stored, and no session repair is queued for it (DoDecrypt's
    # isMam 2). Every other failure -- a sender the room did not name, an
    # untrusted key, a tampered payload -- keeps its placeholder, and what
    # it can read is read as ever.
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
        set p [::taco::omemo::profileOf $encNode]
        # A room's archive: the sender is the occupant the room vouches for
        # (RoomDecrypt), never the room's own JID in @from.
        if {[xsearch $msgNode -get @type] eq "groupchat"} {
            set room [::taco::omemo::roomOf [xsearch $msgNode -get @from]]
            if {$room eq ""} { return [$self SynthesisePlain $msgNode "" "" $p] }
            set r [$self RoomDecrypt $room $msgNode $encNode $mam $when]
            if {$r eq ""} { return [$self SynthesisePlain $msgNode "" "" $p] }
            lassign $r kind body fp p dev kept reason sender
            if {$kind in {keytransport duplicate dropped own}} {
                return [$self SynthesisePlain $msgNode "" "" $p]
            }
            if {$kind eq "decrypt_error" && $skipUnreadable && $reason in {not_for_us crypto}} { return "" }
            return [$self SynthesisePlain $msgNode $body $fp $p $kept]
        }
        set sid [xsearch $encNode header -get @sid]
        if {![string is integer -strict $sid] || $sid <= 0} {
            return [$self SynthesisePlain $msgNode "" "" $p]
        }
        # No identity: the placeholder, as live (OnMessage).
        if {$H eq ""} {
            if {$skipUnreadable} { return "" }
            return [$self SynthesisePlain $msgNode \
                [dict get $::taco::omemo::DECRYPT_FAILED not_for_us] "" $p]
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
                    [dict get $::taco::omemo::DECRYPT_FAILED unknown_sender] "" $p]
            }
        }
        # Our own outgoing stanza echoed by the archive: we never encrypt to
        # ourselves, and the pending row already holds the plaintext.
        if {$peerJid eq $accountJid && $sid == [tacky::omemo::device_id $H]} {
            return [$self SynthesisePlain $msgNode "" "" $p]
        }
        set result [$self DoDecrypt $encNode $peerJid $mam [$self ExpectedTo $msgNode $peerJid] "" $when]
        if {$result eq ""} { return [$self SynthesisePlain $msgNode "" "" $p] }
        lassign $result kind body fp p dev kept reason
        if {$kind in {keytransport duplicate dropped}} {
            return [$self SynthesisePlain $msgNode "" "" $p]
        }
        if {$kind eq "decrypt_error" && $skipUnreadable && $reason in {not_for_us crypto}} { return "" }
        return [$self SynthesisePlain $msgNode $body $fp $p $kept]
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
        set room [::taco::omemo::roomOf $jid]
        if {$room eq "" || [jid resource $jid] ne ""} { return 0 }
        if {[dict exists $Rooms $room]} { return 1 }
        if {![catch {$client muc IsKnown $room} known] && $known} { return 1 }
        if {![catch {$client bookmarks Row $room} bm] && $bm ne ""} { return 1 }
        return [expr {[$self RoomMemory eligible/$room] ne ""}]
    }

    # A row of the group-chat memory, "" when there is none.
    method RoomMemory {key} {
        if {[catch {$store module_get_text $accountId $::taco::omemo::MUC_MODULE $key} v]} {
            return ""
        }
        return $v
    }

    method SetRoomMemory {key value} {
        if {[$self RoomMemory $key] eq $value} return
        $store commit [list [::tacky::storage::op_module_put_text $accountId \
            $::taco::omemo::MUC_MODULE $key $value]]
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
            return [::taco::omemo::roomReasons $info]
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
        if {$affil in $::taco::omemo::MEMBER_AFFILIATIONS} {
            if {[dict getdef $members $jid ""] eq $affil} { return 0 }
            set new [expr {![dict exists $members $jid]}]
            dict set Rooms $room members $jid $affil
            if {$new && $H ne "" && $jid ne $accountJid} { $self WarmMember $jid }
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
        foreach p $::taco::omemo::PROFILES {
            if {![tacky::omemo::has_device_list $H $jid $p]} {
                $self FetchDevicelist $jid $p [list apply {args {}}]
            }
        }
    }

    method OnMucJoining {args} {
        set room [::taco::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} return
        dict unset Rooms $room
        $self RoomEntry $room
    }

    # Joined: the member list, when the room can do OMEMO at all.
    method OnMucJoined {args} {
        set room [::taco::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $self RoomEntry $room
        if {![llength [$self RoomReasons $room]]} { $self FetchMembers $room }
        $self EmitRoomStatus $room
    }

    method OnMucLeft {args} {
        set room [::taco::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} return
        dict unset Rooms $room
    }

    # The room's disco#info: whether it is eligible, remembered for the next
    # connection; a room that just became eligible has its members asked.
    method OnMucRoomInfo {args} {
        set room [::taco::omemo::roomOf [dict get $args -jid]]
        set info [dict get $args -info]
        if {$room eq "" || ![dict getdef $info fetched 0]} return
        set reasons [::taco::omemo::roomReasons $info]
        set before [$self RoomMemory eligible/$room]
        $self SetRoomMemory eligible/$room [expr {[llength $reasons] ? $reasons : "ok"}]
        if {![llength $reasons] && [dict exists $Rooms $room]
                && [dict get $Rooms $room list] eq "none"
                && ![catch {$client muc is_joined -jid $room} joined] && $joined} {
            $self FetchMembers $room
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
    method OnMucPresence {args} {
        set room [::taco::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} return
        set occ [dict get $args -occupant]
        $self RoomEntry $room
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
        set room [::taco::omemo::roomOf [dict get $args -jid]]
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
        set room [::taco::omemo::roomOf [dict get $args -jid]]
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
        dict set OccupantJids $key $real
        catch {$self SetRoomMemory occ/$room/$occId $real}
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
    # {kind body fingerprint profile device kept reason sender}, kind one of
    # DoDecrypt's or `own` (this device's own message, reflected: its row
    # already holds the text, as for our own 1:1 echo), or "" for a
    # malformed element. A sender the room has not named is `unknown_sender`.
    method RoomDecrypt {room stanza encNode isMam {when 0}} {
        set p [::taco::omemo::profileOf $encNode]
        set sid [xsearch $encNode header -get @sid]
        if {![string is integer -strict $sid] || $sid <= 0} { return "" }
        # No identity (a new account still reading its lists, a build without
        # the library): nothing is keyed for this device, and the room gets
        # the placeholder rather than losing the message as malformed.
        if {$H eq ""} { return [list {*}[Failed not_for_us "" $p $sid] ""] }
        set sender [$self RoomSender $room $stanza $isMam]
        if {$sender eq ""} {
            jlog debug "OMEMO $room: [xsearch $stanza -get @from] is no occupant whose\
                real JID the room gave; not decrypted"
            return [list {*}[Failed unknown_sender "" $p $sid] ""]
        }
        if {$sender eq $accountJid && $sid == [tacky::omemo::device_id $H]} {
            return [list own "" "" $p $sid {} "" $sender]
        }
        set r [$self DoDecrypt $encNode $sender $isMam $room $room $when]
        if {$r eq ""} { return "" }
        return [list {*}$r $sender]
    }

    # A live groupchat message, from taco_muc: the stanza to take in -- the
    # message itself when it carries no OMEMO element, else the plaintext
    # one made from it (SynthesisePlain) -- or "" when there is nothing to
    # show (a key transport, a redelivery, a refusal already told). A
    # failure is told as <DecryptFailed>, with the room, and the chat gets
    # its placeholder, as in 1:1.
    method decryptRoomMessage {room stanza} {
        set encNode [$self FindEncrypted $stanza]
        if {$encNode eq ""} { return $stanza }
        set room [::taco::omemo::roomOf $room]
        set r [$self RoomDecrypt $room $stanza $encNode 0 [$self SentAt ${room}?join $stanza]]
        if {$r eq ""} {
            jlog warn "OMEMO drop: malformed <encrypted/> in $room" -stanza $stanza
            return ""
        }
        lassign $r kind body fp p dev kept reason sender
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
        }
        return [$self SynthesisePlain $stanza $body $fp $p $kept]
    }

    # Whether a legacy message in $room may come from a device proven to
    # speak :2 (DoDecrypt): yes when some member speaks only legacy -- lists
    # devices, none of them listed or proven under :2 -- since then legacy
    # is the one profile the whole room reads, and a client speaking both
    # writes it so -- this one too, which then lifts the downgrade rule for
    # the room's legacy send (EncryptRoom). A member the room invents can
    # make it so, but a room
    # that invents a member reads the room whatever the profile; a member
    # we have seen speak :2 cannot be made to look legacy-only.
    # With the downgrade rule off (:2 off, downgradeRule) every room is
    # legacy and allows it.
    method RoomAllowsLegacy {room} {
        if {![::taco::omemo::downgradeRule]} { return 1 }
        foreach m [$self RoomMembers $room] {
            set rows [tacky::omemo::peer_devices $H $m]
            if {![llength $rows]} continue
            set v2 0
            foreach row $rows {
                if {"v2" in [dict get $row profiles]} { set v2 1; break }
            }
            if {!$v2} { return 1 }
        }
        return 0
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

    # Produce the encryption of a room message, as EncryptWith does for a
    # chat, or raise:
    #   TACO_OMEMO_NOT_READY           the member list, a device list or a
    #                                  bundle is being fetched
    #   {TACO_OMEMO_TERMINAL ROOM}     the room is not eligible
    #   {TACO_OMEMO_TERMINAL MEMBERS}  some member cannot be encrypted to;
    #                                  omemo <MembersUnreachable> says who
    # The profile is one every member lists a device under, :2 first; it is
    # sent only when it reached every member. A room with a member that
    # speaks only legacy goes out legacy to every device on a legacy list,
    # those proven to speak :2 included (the user's ruling of 2026-10-01).
    # Otherwise, under legacy the library leaves out each device proven to
    # speak :2 (the downgrade rule, per device as in 1:1): a member proven
    # to speak :2 whose :2 keys are missing is left with none and is not
    # reached, and the room fails closed rather than falling back for that
    # member (reason `downgrade`). A
    # profile's encryption that is not sent still moved the ratchets it
    # used; the records are committed, and the next message is read past
    # the gap as any skipped message is.
    method EncryptRoom {room call what} {
        if {$H eq ""} {
            return -code error -errorcode TACO_OMEMO_NOT_READY \
                "OMEMO account not initialised yet"
        }
        set reasons [$self RoomReasons $room]
        if {[llength $reasons]} {
            return -code error -errorcode {TACO_OMEMO_TERMINAL ROOM} \
                "$room cannot use OMEMO ([join $reasons {, }])"
        }
        $self RoomEntry $room
        if {[dict get $Rooms $room list] in {none pending}} {
            if {[dict get $Rooms $room list] eq "none"
                    && ![catch {$client muc is_joined -jid $room} joined] && $joined} {
                $self FetchMembers $room
            }
            return -code error -errorcode TACO_OMEMO_NOT_READY \
                "the member list of $room is not in yet"
        }
        set members [$self RoomMembers $room]
        set unknown 0
        foreach jid [list $accountJid {*}$members] {
            foreach p $::taco::omemo::PROFILES {
                if {![tacky::omemo::has_device_list $H $jid $p]} {
                    $self FetchDevicelist $jid $p [list apply {args {}}]
                    set unknown 1
                }
            }
        }
        if {$unknown} {
            return -code error -errorcode TACO_OMEMO_NOT_READY \
                "device lists of $room's members are being fetched"
        }
        # member -> why it cannot be reached, the first reason found.
        set left [dict create]
        set candidates {}
        foreach p $::taco::omemo::PROFILES {
            set all 1
            foreach m $members {
                if {![llength [dict getdef $Lists [list $m $p] {}]]} { set all 0; break }
            }
            if {$all} { lappend candidates $p }
        }
        foreach m $members {
            set any 0
            foreach p $::taco::omemo::PROFILES {
                if {[llength [dict getdef $Lists [list $m $p] {}]]} { set any 1 }
            }
            if {!$any} { dict set left $m no_devices }
        }
        if {![dict size $left] && ![llength $candidates]} {
            # Every member has devices, but no profile is on all of them:
            # those without the newer one are what keeps it from the room.
            set best [lindex $::taco::omemo::PROFILES 0]
            foreach m $members {
                if {![llength [dict getdef $Lists [list $m $best] {}]]} {
                    dict set left $m no_common_profile
                }
            }
        }
        if {![dict size $left]} {
            # Where a member speaks only legacy, the room goes out legacy as a
            # whole, to every member's device on a legacy list -- those proven
            # to speak :2 too, whose :2 keys are as good as ever: the room is
            # legacy for everyone, as every dual-stack client writes it, and
            # nobody on the path chose that (RoomAllowsLegacy, which reads the
            # room's messages by the same rule).
            set lift [$self RoomAllowsLegacy $room]
            foreach p $candidates {
                set flags [expr {$p eq "legacy" && $lift ? "lift_downgrade" : ""}]
                set r [tacky::omemo::$call $H $p $members [{*}$what $p] {*}$flags]
                switch -- [dict get $r status] {
                    not_ready {
                        foreach jid [dict get $r missing_device_lists] {
                            $self FetchDevicelist $jid $p [list apply {args {}}]
                        }
                        foreach addr [dict get $r missing_bundles] {
                            lassign $addr jid dev
                            $self FetchBundle $jid $dev $p [list apply {args {}}]
                        }
                        jlog debug "OMEMO $call $p -> $room: not ready\
                            ([llength [dict get $r missing_bundles]] bundle(s) to fetch)"
                        return -code error -errorcode TACO_OMEMO_NOT_READY \
                            "fetching keys for $room's members"
                    }
                    ok {
                        $self Commit
                        set reached {}
                        foreach addr [dict get $r recipients] {
                            lappend reached [jid norm [lindex $addr 0]]
                        }
                        set missing {}
                        foreach m $members {
                            if {$m ni $reached} { lappend missing $m }
                        }
                        if {![llength $missing]} {
                            jlog debug "OMEMO $call $p -> $room: [llength $members] member(s),\
                                [llength [dict get $r recipients]] device(s)"
                            $self RoomSent $room $p
                            dict set r profile $p
                            return $r
                        }
                    }
                    default { set missing $members }
                }
                set downgraded {}
                foreach addr [dict getdef $r downgraded {}] {
                    lappend downgraded [jid norm [lindex $addr 0]]
                }
                foreach m $missing {
                    if {[dict exists $left $m]} continue
                    dict set left $m [expr {$m in $downgraded ? "downgrade" : "no_usable_device"}]
                }
            }
        }
        $self RoomLeftOut $room $left
        return -code error -errorcode {TACO_OMEMO_TERMINAL MEMBERS} \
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
        if {"downgrade" in [dict values $left]} { $self EmitTrustList $room }
        $self EmitRoomStatus $room
    }

    method UnreachableList {left} {
        set out {}
        foreach m [lsort [dict keys $left]] {
            lappend out [dict create jid $m reason [dict get $left $m]]
        }
        return $out
    }

    method RoomStatus {room} {
        set reasons [$self RoomReasons $room]
        set st [expr {[dict exists $Rooms $room] ? [dict get $Rooms $room] : {}}]
        return [dict create \
            jid         $room \
            eligible    [expr {![llength $reasons]}] \
            reasons     $reasons \
            enabled     [$self IsRoomEnabled $room] \
            member_list [dict getdef $st list none] \
            members     [$self RoomMembers $room] \
            profile     [dict getdef $st profile ""] \
            unreachable [$self UnreachableList [dict getdef $st unreachable {}]]]
    }

    # <RoomStatus>, when it says something new.
    method EmitRoomStatus {room} {
        set status [$self RoomStatus $room]
        if {[dict exists $Rooms $room]} {
            if {[dict get $Rooms $room shown] eq $status} return
            dict set Rooms $room shown $status
        }
        $client emit omemo <RoomStatus> -jid $room -status $status
    }

    # room_status -jid $room: whether the room can use OMEMO and why not,
    # whether it is on, who it is encrypted to, under which profile the
    # last message went and who stopped the last one that failed.
    tackymethod room_status {args} {
        set room [::taco::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} { return -code error "not a room JID: [dict get $args -jid]" }
        return [$self RoomStatus $room]
    }

    # =====================================================================
    # Healing
    # =====================================================================

    # Rebuild a broken session: fetch the peer's bundle afresh (the library
    # will not heal on the one that produced the broken session) and send the
    # key-transport message the library builds, so the peer adopts a session
    # we share. Rate-limited per device and profile, here and in the library; `force` is
    # the user's reset (reset_sessions), which goes past both windows.
    method Heal {jid dev p {force 0}} {
        set key [list $jid $dev $p]
        set now [clock milliseconds]
        if {!$force && [dict exists $HealAt $key] && $now < [dict get $HealAt $key]} {
            jlog debug "OMEMO heal $jid/$dev: inside the window, skipped"
            return
        }
        dict set HealAt $key [expr {$now + $::taco::omemo::HEAL_WINDOW_MS}]
        jlog debug "OMEMO heal $jid/$dev ($p): fetching bundle[expr {$force ? " (reset)" : ""}]"
        $self FetchBundle $jid $dev $p [mymethod AfterHealBundle $force]
    }

    method AfterHealBundle {force jid dev p ok} {
        if {!$ok || $H eq ""} {
            jlog debug "OMEMO heal $jid/$dev: no usable bundle"
            return
        }
        # The library keeps its own window from the clock it is handed
        # (AO_HEAL_WINDOW_SECONDS from the last heal's `now`). A reset hands
        # it a clock one window ahead: the heal it just refused goes through,
        # and the device's next automatic heal waits a window from that
        # point rather than from now -- a minute more of quiet after a
        # deliberate re-key, which is the right way round.
        set now [clock seconds]
        if {$force} { incr now [expr {$::taco::omemo::HEAL_WINDOW_MS / 1000}] }
        # A bundle the ratchet refuses (a pre-key that does not decode) is a
        # raised error, not a status: logged here rather than left to the
        # background error handler. The session the heal meant to replace
        # is still in place (review 2026-09-29, c M5).
        if {[catch {tacky::omemo::heal $H $p $jid $dev $now} h]} {
            jlog warn "OMEMO heal $jid/$dev ($p): the bundle did not build a session: $h"
            $self Commit
            return
        }
        if {[dict get $h status] ne "ok"} {
            jlog debug "OMEMO heal $jid/$dev: [dict get $h status]"
            return
        }
        $self Commit
        $self SendEmpty $jid $p [dict get $h enc]
        jlog debug "OMEMO heal $jid/$dev ($p): re-keyed, key transport sent"
        $self NotifySessionReady $jid
    }

    # An empty OMEMO message to one device (XEP-0384: after AO_HEARTBEAT_AFTER
    # messages read from it with none sent back), over the session that is
    # there -- nothing is fetched or rebuilt -- so its sending chain gets the
    # reply its forward secrecy waits for. No payload, like a heal's key
    # transport, and a store hint so it reaches a device that is offline.
    method Heartbeat {jid dev p} {
        if {$H eq ""} return
        if {[catch {tacky::omemo::heartbeat $H $p $jid $dev} h]} {
            jlog warn "OMEMO heartbeat $jid/$dev ($p): $h"
            return
        }
        if {[dict get $h status] ne "ok"} {
            jlog debug "OMEMO heartbeat $jid/$dev ($p): [dict get $h status]"
            return
        }
        $self Commit
        $self SendEmpty $jid $p [dict get $h enc]
        jlog debug "OMEMO heartbeat $jid/$dev ($p): sent"
    }

    # The message around a payload-less <encrypted/> (a heal's key transport,
    # a heartbeat), as the old stack wrote it (reports/OMEMO_issues.md §8): a
    # store hint always, so it reaches a device that is offline, and under :2
    # an EME hint naming the namespace, without a name; a legacy one carries
    # none. No body: there is nothing for a client without OMEMO to be told.
    method SendEmpty {jid p enc} {
        $client write [j message -to $jid -type chat {
            j #as-is [::taco::omemo::encToNode $enc]
            if {$p eq "v2"} {
                j encryption -ns $::taco::omemo::NS_EME -namespace [::taco::omemo::ns v2]
            }
            j store -ns $::taco::omemo::NS_HINTS
        }]
    }

    # =====================================================================
    # Our own identities, listed and wiped by hand
    # =====================================================================
    #
    # An account collects identities: every install publishes a device id on
    # our lists and a bundle beside it, and 0.9.9-alpha1 published them under
    # OMEMO 2 as well, where nothing of ours reads or writes while V2_ENABLED
    # is 0. What the module prunes on its own (OwnBundleGone, PruneIdleOwn)
    # is conservative by design. The user's ruling of 2026-10-01: no more
    # automatic cleanup than that, but a manual call to wipe them -- all, or
    # one by one, OMEMO 2 included. So everything here reads and writes both
    # profiles whatever PROFILES says, and none of it goes through what
    # PROFILES drives (FetchDevicelist, ApplyDevicelist): a listing changes
    # nothing, and a wipe changes only what it was asked to.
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
    # <IdentityReady> with the new device id. Under a profile it does not
    # speak (:2 while V2_ENABLED is 0) its publication is a leftover like
    # any other device's, and wipe_own_devices takes it without -include_self.
    #
    # What could put a wiped device back. Our own list's +notify
    # (ApplyDevicelist) republishes only when this device is missing from it,
    # and adds only this device's id. A publish built from the list as it was
    # before the wipe (FlushOwnPrunes, set_device_label, retireDevice) goes
    # through PublishDevicelist, which leaves out what a wipe in flight is
    # taking off (Wiped). The :2 list is published by nothing else while
    # V2_ENABLED is 0. Another client still running under a wiped id puts
    # itself back when it next connects, as every client does: wiping a
    # device in use is a choice the listing lets the user see before making.
    #
    # Local state goes with a wiped device of ours: its session under the
    # profile wiped, and, once no list of ours names it any more, its key and
    # trust row too (tacky::omemo::forget_device), so it leaves trust_list.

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
            ::taco::omemo::answerError $onerr {OMEMO OWN_UNREADABLE} $err
            return
        }
        ::taco::omemo::answer $cb [$self OwnDeviceRows $inv]
    }

    method OwnDeviceRows {inv} {
        set own [expr {$H eq "" ? 0 : [tacky::omemo::device_id $H]}]
        # What this device knows of each of our other devices: its trust and
        # when a message of its last decrypted here (trust_list's rows).
        set known [dict create]
        if {$H ne ""} {
            foreach row [tacky::omemo::peer_devices $H $accountJid] {
                # This device is no one's to judge (trust), nor heard from.
                if {[dict get $row device] == $own} continue
                dict set known [dict get $row device] [dict create \
                    trust [dict get $row trust] last_active [dict get $row last_active]]
            }
        }
        set rows [list]
        foreach dev [::taco::omemo::inventoryDevices $inv $own] {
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
    # the one its legacy bundle carries (the wire form's 0x05 dropped, as
    # tacky_omemo.h's fingerprint does), else the one on record for it, ""
    # when there is none (a :2 bundle's key is the Ed25519 form, which only
    # the library converts).
    method OwnDeviceFingerprint {inv dev own} {
        if {$H ne "" && $dev == $own} { return [tacky::omemo::fingerprint $H] }
        set key [dict getdef [dict get $inv keys] $dev ""]
        if {[string length $key] == 33 && [string index $key 0] eq "\x05"} {
            set key [string range $key 1 end]
        }
        if {[string length $key] == 32} { return [binary encode hex $key] }
        if {$H eq ""} { return "" }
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
        if {$H eq ""} {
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
            ::taco::omemo::answerError $onerr {OMEMO OWN_UNREADABLE} $err
            return
        }
        if {$H eq ""} {
            set Wiping 0
            ::taco::omemo::answerError $onerr {OMEMO NOT_READY} "OMEMO is not ready"
            return
        }
        set own [tacky::omemo::device_id $H]
        # pending starts at 1, for this setup itself, so that no answer can
        # finish the wipe before every request is out.
        set Wipe [dict create cb $cb pending 1 inv $inv results {} remaining {} own $own]
        foreach p $profiles {
            set listed [dict get $inv lists $p]
            set bundled [dict get $inv bundles $p]
            set here [lsort -unique -integer [concat $listed $bundled]]
            if {$which eq "all"} {
                set targets [lmap d $here {
                    if {$d == $own && !$includeSelf && $p in $::taco::omemo::PROFILES} continue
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
                ::taco::omemo::answer $cb [dict create ok 1 renewed 0 device $own results {}]
            } else {
                ::taco::omemo::answerError $onerr {OMEMO NO_DEVICE} \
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
        set node [tacky::omemo::devices_node $p]
        if {![llength $left]} {
            $client iq request -type set -payload \
                [j pubsub -ns $::taco::omemo::NS_PUBSUB_OWNER { j delete -node $node }] \
                -command [mymethod OnWipeOwnList $p $left $off]
            return
        }
        # Every other entry and label as published: only the wiped go.
        set labels [dict filter $labels script {dev entry} { expr {$dev in $left} }]
        $self Publish $node current [::taco::omemo::deviceListToNode $p $left $labels] 1 0 \
            [mymethod OnWipeOwnListPublished $p $left $off $labels]
    }

    method OnWipeOwnListPublished {p left off labels withOptions stanza} {
        if {$withOptions && [xsearch $stanza -get @type] eq "error"} {
            # As PublishDevicelist does: a server that refuses the options
            # gets the list bare, and then its node opened.
            jlog warn "OMEMO $p device list publish (wipe) rejected with options\
                ([xsearch $stanza error * -gather tag]); publishing bare"
            $self Publish [tacky::omemo::devices_node $p] current \
                [::taco::omemo::deviceListToNode $p $left $labels] 0 0 \
                [mymethod OnWipeOwnListPublished $p $left $off $labels]
            return
        }
        if {!$withOptions && [xsearch $stanza -get @type] ne "error"} {
            $self MakeNodeOpen [tacky::omemo::devices_node $p]
        }
        $self OnWipeOwnList $p $left $off $stanza
    }

    method OnWipeOwnList {p left off stanza} {
        set cond [::taco::omemo::errorCondition $stanza]
        # A list node already gone has nothing left to take anyone off.
        set outcome [expr {$cond eq "" ? "removed"
            : $cond eq "item-not-found" ? "absent" : $cond}]
        if {$outcome ne $cond && $p in $::taco::omemo::PROFILES && $H ne ""} {
            # What the server now holds, as OnDevicelistPublished records it.
            dict set Lists [list $accountJid $p] $left
            tacky::omemo::set_device_list $H $accountJid $p $left
            $self Commit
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
                    [j pubsub -ns $::taco::omemo::NS_PUBSUB_OWNER {
                        j delete -node [tacky::omemo::bundles_node legacy $d]
                    }] -command [mymethod OnWipeOwnBundle $p [list $d]]
            }
            return
        }
        set node [::taco::omemo::v2BundlesNode]
        if {[llength [lmap id $v2items { if {$id in $devices} continue; set id }]] == 0} {
            # Nothing would be left on the :2 bundles node: delete it.
            dict incr Wipe pending
            $client iq request -type set -payload \
                [j pubsub -ns $::taco::omemo::NS_PUBSUB_OWNER { j delete -node $node }] \
                -command [mymethod OnWipeOwnBundle $p $devices]
            return
        }
        foreach d $devices {
            dict incr Wipe pending
            $client iq request -type set -payload [j pubsub -ns $::taco::omemo::NS_PUBSUB {
                j retract -node $node -notify true { j item -id $d }
            }] -command [mymethod OnWipeOwnBundle $p [list $d]]
        }
    }

    method OnWipeOwnBundle {p devices stanza} {
        set cond [::taco::omemo::errorCondition $stanza]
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
        if {$H ne ""} {
            set changed 0
            dict for {d ps} $gone {
                if {$d == $own} {
                    foreach p $ps { if {$p in $::taco::omemo::PROFILES} { set renew 1 } }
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
                    foreach p $ps { tacky::omemo::forget_device $H $accountJid $d $p }
                } else {
                    tacky::omemo::forget_device $H $accountJid $d
                }
                foreach p $ps {
                    if {[dict exists $OwnGone [list $d $p]]} {
                        catch {after cancel [dict get $OwnGone [list $d $p]]}
                        dict unset OwnGone [list $d $p]
                    }
                }
                set changed 1
            }
            if {$changed} { $self Commit }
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
        if {$H ne ""} { $self EmitTrustList $accountJid }
        set rows [list]
        foreach key [lsort -index 0 -integer [dict keys $results]] {
            lassign $key d p
            lappend rows [dict create device $d profile $p this [expr {$d == $own}] \
                {*}[dict get $results $key]]
        }
        ::taco::omemo::answer [dict get $w cb] [dict create ok $ok renewed $renew \
            device [expr {$H eq "" ? 0 : [tacky::omemo::device_id $H]}] results $rows]
    }

    # A fresh identity in place of this device's, which a wipe took off a
    # list it speaks: what a reinstall does, without the reinstall. The
    # identity, its keys and its sessions go; what we know of peers (their
    # keys, our trust in them) stays, as for a backup import (EnsureAccount).
    # The new device id is drawn clear of $taken, the new device goes onto
    # our lists as they now stand ($remaining, profile -> devices) and its
    # bundle is published, all as for a new account's first connect; the
    # peers' lists this connection has read are handed to the new handle,
    # which knows none of them yet.
    method RenewIdentity {taken remaining} {
        set old [tacky::omemo::device_id $H]
        set ops [list]
        foreach {key value} [$store module_prefix $accountId $::taco::omemo::MODULE] {
            if {[string match peer/* $key] || [string match trust/* $key]} continue
            lappend ops [::tacky::storage::op_module_delete $accountId \
                $::taco::omemo::MODULE $key]
        }
        tacky::omemo::close $H
        set H ""
        if {[llength $ops]} { $store commit $ops }
        jlog inform "OMEMO this device ($old) was wiped from our lists; making a new identity"
        $self EnsureAccount $taken
        dict for {key devices} $Lists {
            lassign $key jid p
            if {$jid eq $accountJid} continue
            tacky::omemo::set_device_list $H $jid $p $devices
        }
        foreach p $::taco::omemo::PROFILES {
            set devices [dict getdef $remaining $p \
                [dict getdef $Lists [list $accountJid $p] {}]]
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
            $self InventoryAsk $n [j pubsub -ns $::taco::omemo::NS_PUBSUB {
                j items -node [tacky::omemo::devices_node $p]
            }] [list InventoryList $p]
        }
        $self InventoryAsk $n [j pubsub -ns $::taco::omemo::NS_PUBSUB {
            j items -node [::taco::omemo::v2BundlesNode]
        }] InventoryV2Bundles
        $self InventoryAsk $n [j query -ns $::taco::omemo::NS_DISCO_ITEMS] \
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
        set cond [::taco::omemo::errorCondition $stanza]
        jlog warn "OMEMO reading our $what: $cond"
        if {[dict get $Inventories $n error] eq ""} {
            dict set Inventories $n error "our $what could not be read: $cond"
        }
    }

    method InventoryList {p n stanza} {
        set cond [::taco::omemo::errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "$p device list" $stanza; return }
        set node [::taco::omemo::listElementOf $stanza $p]
        if {$node eq ""} return
        set labels {}
        if {[catch {::taco::omemo::deviceListFromNode $node skipped labels} devices]} {
            jlog warn "OMEMO our $p device list unreadable: $devices"
            set devices {}
        }
        dict set Inventories $n lists $p $devices
        if {$p eq "v2"} { dict set Inventories $n labels $labels }
    }

    method InventoryV2Bundles {n stanza} {
        set cond [::taco::omemo::errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "OMEMO 2 bundles" $stanza; return }
        set ids {}
        set with {}
        foreach item [xsearch $stanza pubsub items item] {
            set id [xsearch $item -get @id]
            if {![string is entier -strict $id]} continue
            lappend ids $id
            if {[llength [xsearch $item bundle -ns [::taco::omemo::ns v2]]]} { lappend with $id }
        }
        dict set Inventories $n v2items $ids
        dict set Inventories $n bundles v2 $with
    }

    # disco#items on our JID: the PEP nodes we own, of which the legacy
    # bundle nodes are what we want. A server that does not answer it only
    # costs a fetch per device.
    method InventoryNodes {n stanza} {
        if {[::taco::omemo::errorCondition $stanza] ne ""} return
        set prefix [string range [tacky::omemo::bundles_node legacy 1] 0 end-1]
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
        set own [expr {$H eq "" ? 0 : [tacky::omemo::device_id $H]}]
        set nodes [dict get $inv nodes]
        set want [lsort -unique -integer [concat \
            [dict get $inv lists legacy] [dict get $inv lists v2] \
            [dict get $inv bundles v2] [expr {$nodes eq "unknown" ? {} : $nodes}] \
            [expr {$own ? [list $own] : {}}]]]
        foreach dev $want {
            if {$nodes ne "unknown" && $dev ni $nodes} continue
            $self InventoryAsk $n [j pubsub -ns $::taco::omemo::NS_PUBSUB {
                j items -node [tacky::omemo::bundles_node legacy $dev]
            }] [list InventoryLegacyBundle $dev]
        }
    }

    method InventoryLegacyBundle {dev n stanza} {
        set cond [::taco::omemo::errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "legacy bundle of $dev" $stanza; return }
        set bnode [$self FindBundle $stanza legacy $dev]
        if {$bnode eq ""} return
        set have [dict get $Inventories $n bundles legacy]
        dict set Inventories $n bundles legacy [linsert $have end $dev]
        set ik [lindex [xsearch $bnode identityKey] 0]
        if {$ik ne "" && ![catch {::taco::omemo::b64in [dict get $ik body]} key]} {
            dict set Inventories $n keys $dev $key
        }
    }

    # =====================================================================
    # Public introspection / control
    # =====================================================================

    tackymethod own_fingerprint {args} {
        if {$H eq ""} { return {} }
        return [tacky::omemo::fingerprint $H]
    }

    # 0 is no device id (XEP-0384's are 1 to 2^31-1): the identity does not
    # exist yet.
    tackymethod device_id {args} {
        if {$H eq ""} { return 0 }
        return [tacky::omemo::device_id $H]
    }

    tackymethod account_jid {args} { return $accountJid }

    # device_list -jid $peerJid -> the peer's devices under either profile,
    # as known this connection (empty when nothing has been fetched).
    tackymethod device_list {args} {
        set peerJid [dict get $args -jid]
        set out [list]
        foreach p $::taco::omemo::PROFILES {
            foreach d [dict getdef $Lists [list $peerJid $p] {}] {
                if {$d ni $out} { lappend out $d }
            }
        }
        return $out
    }

    # Warm a peer: fetch both device lists (and, through ApplyDevicelist, the
    # bundles of their devices) so a later encrypt is a cache hit. -command
    # fires once both lists have answered, as {*}$cb $peerJid $devices.
    method prepare_chat {args} {
        array set opts {-command {apply {args {}}}}
        array set opts $args
        set peerJid $opts(-jid)
        dict set PrepareState $peerJid \
            [dict create pending [llength $::taco::omemo::PROFILES] cb $opts(-command)]
        foreach p $::taco::omemo::PROFILES {
            $self FetchDevicelist $peerJid $p [mymethod AfterPrepareChat]
        }
    }
    # peerJid -> {pending N cb C} for prepare_chat calls still waiting.
    variable PrepareState {}

    method AfterPrepareChat {peerJid p devices known {final 1}} {
        if {![dict exists $PrepareState $peerJid]} return
        set state [dict get $PrepareState $peerJid]
        dict incr state pending -1
        if {[dict get $state pending] > 0} {
            dict set PrepareState $peerJid $state
            return
        }
        dict unset PrepareState $peerJid
        {*}[dict get $state cb] $peerJid [$self device_list -jid $peerJid]
    }

    # trust_list -jid $peerJid -> every device the account knows for that peer:
    # {device <id> trust <state> active <0|1> fingerprint <hex>
    #  new_fingerprint <hex or ""> label <text> profiles {v2 legacy}
    #  downgrade <0|1> last_active <secs>}, new_fingerprint being the key a
    # compromised device now claims, profiles the generations it speaks
    # (listed now, or proven before), downgrade whether it is proven to speak
    # :2 and its :2 keys are missing, so that nothing reaches it (the
    # downgrade rule), last_active when its latest message that decrypted
    # was sent (unix seconds, 0 for none; DoDecrypt's $when).
    # For a room, the rows of every member's devices (not our own: those are
    # our account's list), each naming its member in `jid`.
    tackymethod trust_list {args} {
        if {$H eq ""} { return [list] }
        set jid [dict get $args -jid]
        if {[$self IsRoom $jid]} {
            set out [list]
            foreach m [$self RoomMembers [::taco::omemo::roomOf $jid]] {
                lappend out {*}[$self trust_list -jid $m]
            }
            return $out
        }
        set out [list]
        foreach row [tacky::omemo::peer_devices $H $jid] {
            # A profile we do not speak (:2 off, V2_ENABLED) is no generation
            # this device is reached under, whatever its stored rows proved,
            # and the downgrade rule it would feed is lifted (downgradeRule).
            dict set row profiles [lmap q [dict get $row profiles] {
                if {$q ni $::taco::omemo::PROFILES} continue
                set q
            }]
            if {![::taco::omemo::downgradeRule]} { dict set row downgrade 0 }
            lappend out [dict create \
                jid             $jid \
                device          [dict get $row device] \
                trust           [dict get $row trust] \
                active          [dict get $row active] \
                fingerprint     [dict get $row fingerprint] \
                new_fingerprint [dict get $row new_fingerprint] \
                label           [$self DeviceLabel $jid [dict get $row device]] \
                profiles        [dict get $row profiles] \
                downgrade       [dict get $row downgrade] \
                last_active     [dict get $row last_active] \
                verified        [expr {[dict get $row trust] eq "trusted"
                    && [$self Verified $jid [dict get $row device] [dict get $row fingerprint]]}]]
        }
        return $out
    }

    # Blind Trust Before Verification, an account setting the library persists
    # with the identity. On for an account that has none yet.
    tackymethod blind_trust {args} {
        if {$H eq ""} { return 1 }
        return [tacky::omemo::blind_trust $H]
    }

    tackymethod set_blind_trust {args} {
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        if {$H eq ""} {
            return -code error "OMEMO account not initialised yet"
        }
        tacky::omemo::set_blind_trust $H $v
        $self Commit
        $client emit omemo <BlindTrust> -value $v
        return $v
    }

    # Per-chat OMEMO toggle -- the user's choice, in this account's settings
    # under omemo.enabled.<jid>. Read at send time by taco_message.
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
    # `omemo`, `BuildMessageStanza` threw TACO_OMEMO_NOT_READY, and the message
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
            return [$self IsRoomEnabled [::taco::omemo::roomOf $peerJid]]
        }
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
        if {$H eq ""} { return unknown }
        if {$peerJid eq $accountJid} { return yes }
        if {[llength [tacky::omemo::peer_devices $H $peerJid]]} { return yes }
        set unknown 0
        foreach p $::taco::omemo::PROFILES {
            if {![tacky::omemo::has_device_list $H $peerJid $p]} {
                set unknown 1
                continue
            }
            if {[llength [dict getdef $Lists [list $peerJid $p] {}]]} { return yes }
        }
        return [expr {$unknown ? "unknown" : "no"}]
    }

    # Whether a message stamped `omemo` by the default alone may go out in
    # the clear: no choice of the user's for the chat, and its peer has
    # shown it has no OMEMO at all (PeerSupport `no`). taco_message asks it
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
    method ChatState {jid} {
        set v [$self ExplicitChoice [expr {[$self IsRoom $jid]
            ? [::taco::omemo::roomOf $jid] : $jid}]]
        set explicit [expr {$v ne ""}]
        if {[$self IsRoom $jid]} {
            set room [::taco::omemo::roomOf $jid]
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
        return $out
    }

    tackymethod chat_state {args} {
        return [$self ChatState [dict get $args -jid]]
    }

    method EmitChatState {jid} {
        set st [$self ChatState $jid]
        $client emit omemo <ChatState> -jid [dict get $st jid] -state $st
    }

    # A room's switch is kept under its bare JID; switching one on that is
    # not eligible is refused, with the reasons (RoomReasons), and changes
    # nothing. Switching one off is always taken.
    tackymethod set_enabled {args} {
        set peerJid [dict get $args -jid]
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        if {[$self IsRoom $peerJid]} {
            set room [::taco::omemo::roomOf $peerJid]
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
            return $v
        }
        $client setting set -key omemo.enabled.$peerJid -value $v
        $client emit omemo <Enabled> -jid $peerJid -value [$self IsEnabled $peerJid]
        $self EmitChatState $peerJid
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
            <Enabled>    {
                $client emit omemo <Enabled> -jid $opts(-jid) -value [$self IsEnabled $opts(-jid)]
            }
            <ChatState>  { $self EmitChatState $opts(-jid) }
            <RoomStatus> {
                set room [::taco::omemo::roomOf $opts(-jid)]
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
    tackymethod trust {args} {
        set peerJid  [dict get $args -jid]
        set peerDev  [dict get $args -device]
        set newState [dict get $args -state]
        if {$newState ni {undecided trusted untrusted compromised}} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "unknown trust state: $newState"
        }
        if {$newState eq "compromised"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "compromised is system-set only"
        }
        if {$H eq ""} {
            return -code error -errorcode {OMEMO TRUST_NO_DEVICE} \
                "no trust row for $peerJid/$peerDev"
        }
        if {[jid bare $peerJid] eq $accountJid && $peerDev == [tacky::omemo::device_id $H]} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "this device's own trust is not settable"
        }
        set current [tacky::omemo::trust $H $peerJid $peerDev]
        if {$current eq "compromised"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} "compromised is sticky"
        }
        if {[catch {tacky::omemo::set_trust $H $peerJid $peerDev $newState} err opts]} {
            switch -- [lindex [dict get $opts -errorcode] 3] {
                NO_SESSION {
                    # Listed, but its key is not in yet -- a device that has
                    # only just logged in: its bundle is fetched now and the
                    # choice applied when it lands (ApplyPendingTrust),
                    # rather than refused until a message has gone both ways.
                    set ps [$self ListedProfiles $peerJid $peerDev]
                    if {![llength $ps]} {
                        return -code error -errorcode {OMEMO TRUST_NO_DEVICE} \
                            "no trust row for $peerJid/$peerDev"
                    }
                    dict set PendingTrust [list $peerJid $peerDev] $newState
                    foreach p $ps {
                        $self FetchBundle $peerJid $peerDev $p [mymethod ApplyPendingTrust] 1
                    }
                    return
                }
                default { return -options $opts $err }
            }
        }
        $self Commit
        $self NoteVerified $peerJid $peerDev $newState
        if {$current eq $newState} return
        $client emit omemo <TrustChanged> -jid $peerJid -device $peerDev -state $newState
        $self EmitTrustList $peerJid
    }

    # forget_inactive -jid $jid -> how many devices it forgot
    # The user's "Clear inactive devices": every device of $jid that no list
    # names any more -- an old install, a reinstalled phone -- has its key,
    # sessions and trust row deleted here (tacky::omemo::forget_device), so
    # it leaves trust_list. Nothing goes to the server: the lists already
    # leave it out. This device is never one; a device listed again later
    # is fetched afresh, as any new one.
    tackymethod forget_inactive {args} {
        set jid [dict get $args -jid]
        if {$H eq ""} { return 0 }
        set own [tacky::omemo::device_id $H]
        set n 0
        foreach row [tacky::omemo::peer_devices $H $jid] {
            set dev [dict get $row device]
            if {[dict get $row active]} continue
            if {$jid eq $accountJid && $dev == $own} continue
            if {[catch {tacky::omemo::forget_device $H $jid $dev} err]} {
                jlog warn "OMEMO $jid/$dev: not forgotten: $err"
                continue
            }
            dict unset PendingTrust [list $jid $dev]
            catch {$store commit [list [::tacky::storage::op_module_put_text $accountId \
                $::taco::omemo::VERIFIED_MODULE "$jid $dev" ""]]}
            incr n
        }
        if {$n} {
            $self Commit
            $self EmitTrustList $jid
        }
        return $n
    }

    # The profiles whose list of $jid names $dev.
    method ListedProfiles {jid dev} {
        set out {}
        foreach p $::taco::omemo::PROFILES {
            if {$dev in [dict getdef $Lists [list $jid $p] {}]} { lappend out $p }
        }
        return $out
    }

    # A bundle fetched for a trust the user chose before the key was in
    # (trust): the choice is applied now, once, as `trust` would have.
    method ApplyPendingTrust {jid dev p ok} {
        set key [list $jid $dev]
        if {!$ok || ![dict exists $PendingTrust $key] || $H eq ""} return
        set state [dict get $PendingTrust $key]
        if {[catch {tacky::omemo::set_trust $H $jid $dev $state} err]} {
            jlog debug "OMEMO $jid/$dev: the trust chosen before its key arrived not applied: $err"
            return
        }
        dict unset PendingTrust $key
        $self Commit
        $self NoteVerified $jid $dev $state
        $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
        $self EmitTrustList $jid
    }

    # Whether the user trusted this key themselves (the trust picker, Set
    # all, a scanned code), as against blind trust: the fingerprint they
    # trusted is kept, so a key that changed since is not "verified".
    method Verified {jid dev fp} {
        if {$fp eq ""} { return 0 }
        if {[catch {$store module_get_text $accountId $::taco::omemo::VERIFIED_MODULE "$jid $dev"} v]} {
            return 0
        }
        return [expr {$v eq $fp}]
    }

    # The user's own choice for a device: trusted keeps its key as verified,
    # anything else forgets it.
    method NoteVerified {jid dev state} {
        set fp [expr {$state eq "trusted" ? [$self Fingerprint $jid $dev] : ""}]
        catch {$store commit [list [::tacky::storage::op_module_put_text $accountId \
            $::taco::omemo::VERIFIED_MODULE "$jid $dev" $fp]]}
    }

    # reset_sessions -jid $peerJid -> how many devices it re-keys
    # The user's "Reset sessions" (the FFI app's reset_peer): every device of
    # the peer known this connection gets a fresh bundle and a key transport,
    # exactly the heal a broken session gets, but now and past the heal
    # window. Trust is untouched. Refused while no device is known -- the
    # lists arrive once the chat has been prepared or a message has come.
    tackymethod reset_sessions {args} {
        set peerJid [dict get $args -jid]
        if {$H eq ""} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set n 0
        foreach p $::taco::omemo::PROFILES {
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

    # accept_identity -jid $peerJid -device $peerDev
    # The user has checked the new fingerprint: forget the old key and session
    # and start over with the device as undecided.
    tackymethod accept_identity {args} {
        set peerJid [dict get $args -jid]
        set peerDev [dict get $args -device]
        if {$H eq "" || [tacky::omemo::trust $H $peerJid $peerDev] ne "compromised"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "$peerJid/$peerDev is not compromised"
        }
        tacky::omemo::accept_identity $H $peerJid $peerDev
        $self Commit
        $client emit omemo <TrustChanged> -jid $peerJid -device $peerDev -state undecided
        $self EmitTrustList $peerJid
    }

    # The per-chat OMEMO mode (RESERVED at 0.9.9-alpha6, reserved.tcl): which
    # profiles a chat speaks -- legacy (0.3 alone), modern (OMEMO 2 with
    # XEP-0420 alone, a 0.3-only device refused) or auto (the double
    # envelope, both as the peer's devices demand; the default). What exists
    # today is V2_ENABLED, one switch for the whole module; the mode is the
    # per-chat floor over it, and OmemoTrust's profiles and downgrade already
    # tell per device what is spoken.
    #   omemo set_mode -acc A -jid J -mode legacy|modern|auto -> ""
    #   omemo mode     -acc A -jid J                          -> the mode
    tackymethod set_mode {args} {
        taco_not_implemented "omemo set_mode" XEP-0384
    }
    tackymethod mode {args} {
        taco_not_implemented "omemo mode" XEP-0384
    }
}
