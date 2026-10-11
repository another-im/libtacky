# tacky_chatsync - what a chat's other devices should know: the mute policy,
# the pinned messages and the draft, synced through private PEP nodes
# (NOTIFY.md 1-3), and the seal those nodes (and tagsync.tcl's tags list
# and chatpinsync.tcl's pinned chats) are encrypted under.
#
# None has a XEP, so the namespaces are ours and said so (ROBOTS.md 7). What
# each node's items carry is a XEP-0477 Pubsub Targeted Encryption (PTE)
# item (pte.tcl) under our own mechanism, urn:tacky:sealed:1:
#
#   <encrypted xmlns='urn:xmpp:pte:0' by='<account bare JID>'
#              type='urn:tacky:sealed:1'>
#     <sealed xmlns='urn:tacky:sealed:1' ts='RFC3339' usec='N'>
#       <payload iv='B64'>B64 of AES-256-GCM(plaintext) || tag</payload>
#       <key rid='DEVICE'>B64 of the content key sealed to DEVICE</key>...
#       <sig by='DEVICE'>B64 XEdDSA signature by DEVICE's OMEMO identity</sig>
#     </sealed>
#   </encrypted>
#
# where the plaintext is the XML of the item's real payload, the element
# the node held in clear before (below, per node). Sealed so only the
# account's own devices read it (the server and anyone it shows the node
# to do not), and signed so only one of them can have written it.
#
#   Sealing (::xmpp::client::drafts::seal): a fresh 32-byte content key and 12-byte
#   IV; the plaintext (UTF-8) under AES-256-GCM, the associated data
#     "urn:tacky:sealed:1" 0x00 <node> 0x00 <item id> 0x00 <stamp in
#     microseconds, decimal>
#   so neither the node, the item, nor the stamp can be changed; the
#   content key sealed to each recipient's drafts key (urn:tacky:
#   drafts-keys:0, below) with tackycrypto box_seal (the push envelope:
#   X25519, HKDF-SHA256, AES-256-GCM) under the label
#   "urn:tacky:sealed:1 key"; and the whole signed by this device's OMEMO
#   identity (omemo sign) over (::xmpp::client::drafts::sigMessage)
#     "urn:tacky:sealed:1" 0x00 <account bare JID> 0x00
#       <signing device id, 4 bytes big-endian> <node> 0x00 <item id> 0x00
#       <stamp in microseconds, decimal> 0x00
#     and then, each with a 4-byte big-endian length in front: the IV,
#     the ciphertext, the number of <key/>s, and for each <key/> in order
#     its rid (4 bytes big-endian) and its sealed key
#   so neither the node, the item, the stamp, the content nor the
#   recipients can be moved, altered or added to: an item copied into
#   another node, or under another id, does not verify. This device is
#   always a recipient, with every own device whose drafts key verifies and
#   that OMEMO would encrypt to (SealRecipients).
#
#   Reading: an item is applied only when the PTE element is well formed
#   (exactly one mechanism element, `by` a bare JID, a `type`), `by` is this
#   account's bare JID (pteEnvelope; whatever the server put in the event's
#   from), `type` is urn:tacky:sealed:1 -- an item under another
#   mechanism, OMEMO 2 say, is refused and logged: a ratchet opens it once
#   per device, and these nodes are read again at every connect -- the
#   signature verifies under the identity OMEMO holds for the signing device
#   of ours (omemo verify) and OMEMO would encrypt to that
#   device (this one; or one trusted, or undecided under blind trust while
#   no device of ours is verified: the rule an item is sealed under,
#   OwnDeviceTrusted), and it then opens with this device's key and is the
#   element the node holds. Anything else is refused and logged with a
#   fixed reason, never the content; one that is merely not sealed to this
#   device (it joined later) is logged at debug and changes nothing. The
#   nodes are whitelist, so no contact writes them, but the server does, and
#   it holds every device's public drafts key (it serves the keys node), so
#   it could seal an item of its own making to our devices; that is why a
#   sealed item without a signature is refused as well.
#
#   The server can still hand back an older item this device itself sealed
#   (a replay of the node's past): a draft, a tags list or the pinned chats
#   older than the ones here are never applied (their stamps), but a mute
#   list or the pinned messages carry no ordering a device keeps, as when
#   they were in clear.
#
#   A device without an OMEMO identity (or a build without OMEMO) cannot
#   seal: its drafts, its tags list and its pinned chats stay on it and
#   nothing of them is published; its mute list and pins are published in
#   clear, the element itself as the item's payload, as before PTE, so it
#   does not lose their sync. Each is logged once a connection, never with
#   the content, and no key is ever logged. A device that joins later reads
#   a draft, the tags or the pinned chats once another device saves them
#   again, the mute list and the pins once they next change.
#
#   Read for one release, never written (so a device of v0.9.9-alpha3 or
#   alpha4 and this one interoperate as far as they can): the sealed
#   <draft xmlns='urn:tacky:drafts:1'/> drafts and the tags list were
#   published as (the same cipher, with "urn:tacky:drafts:1" in the
#   associated data, the signature and the key label, the chat JID -- or
#   for the tags list the node's namespace -- in the context's place, and
#   for a draft the body text alone as the plaintext; the same signature
#   rule), and a mute list or pins in clear. An older device reads none of
#   the PTE items: it keeps its own drafts and tags, and it takes a mute
#   list or pins it cannot read as an empty one, so it shows every chat
#   with the default policy and no pins until it upgrades (or the next
#   change from a device without OMEMO).
#
# The nodes:
#
#   urn:tacky:mute:0    one item, id `current`, the whole list each time:
#       <chats xmlns='urn:tacky:mute:0'>
#         <chat jid='J' muted='0|1' mentions='0|1' until='never|RFC3339'/>...
#       </chats>
#     sealed under PTE (the item's stamp: when it was published). A chat
#     that is not listed has the default policy (a room starts muted with
#     mentions on, a 1:1 chat unmuted -- messagestore notifyPolicy). Last
#     writer wins; the list is small. An item with neither a PTE element
#     nor a <chats/> empties the list; a PTE element refused or not
#     readable here changes nothing.
#   urn:tacky:drafts:0  the drafts node: one item per chat, id = the chat
#     JID, sealed under PTE, the plaintext
#       <draft xmlns='urn:tacky:drafts:0' ts='RFC3339' usec='N'><body>text</body></draft>
#     (the element the first clients published in clear) with the same
#     stamp as the <sealed/>; the <sealed/>'s is the one read.
#     The plaintext item itself (<draft xmlns='urn:tacky:drafts:0'/> as
#     the payload) is never read any more (ignored, logged once a
#     connection): the server could as well have written it. This device
#     never writes one; one still on the server goes when the chat's draft
#     is next saved here (the sealed item replaces it, same id) or cleared
#     (retracted).
#     A retracted item is no draft. ts is whole seconds (what the first
#     clients read); usec, 0-999999, the microseconds within that second,
#     so two devices editing within one second still agree on which draft is
#     newer. The newer stamp wins on every device; an equal one is ours.
#     An item whose id is not a chat JID is ignored.
#   urn:tacky:pins:0    one item, id `current`, every chat's pinned
#       messages, the whole list each time, as the mute list (sealed under
#       PTE, in clear without an OMEMO identity):
#       <pins xmlns='urn:tacky:pins:0'>
#         <chat jid='J'><message id='ID' at='RFC3339'/>...</chat>...
#       </pins>
#     ID is the message's server stanza-id, else its origin-id, else the
#     id we sent it under: what every device of the account can find it
#     by (messagestore resolveTargetTs). `at` is when it was pinned; the
#     list is in pinning order. Pins are this account's own (the user,
#     2026-10-05: "Implement 'pinned messages' at least for myself using
#     existing chatstate sync"): nothing is told to the chat's peer.
#     Last writer wins; a chat not listed has none.
#   urn:tacky:drafts-keys:0  one item per device, id = its OMEMO device id,
#     in clear (public keys, signed):
#       <key xmlns='urn:tacky:drafts-keys:0' device='N'>
#         <pub>B64 X25519 public key</pub><sig>B64 XEdDSA signature</sig>
#       </key>
#     Each device's drafts key, the one every sealed item's content key is
#     sealed to: an X25519 pair of its own, made the way the push envelope
#     key is (keypair.tcl) but never the same key, and kept in the module
#     store (chatsync/drafts_private_key, drafts_public_key).
#     sig is the device's OMEMO identity key over
#       "urn:tacky:drafts-keys:0" 0x00 <account bare JID> 0x00
#         <device id, 4 bytes big-endian> <pub>
#     (::xmpp::client::drafts::keyMessage), so the server cannot slip a key of its
#     own in: a key is sealed to only when that signature verifies under the
#     identity OMEMO holds for that device of ours (omemo verify) and
#     OMEMO would encrypt to that device (trusted, or undecided under blind
#     trust while no device of ours is verified).
#   (urn:tacky:tags:0, the tags list, is tagsync.tcl's, and
#   urn:tacky:chatpins:0, the chat list's pinned chats, chatpinsync.tcl's,
#   both sealed the same way through sealFor / pteEnvelope / openSealed.)
#
# All four nodes are published XEP-0223 style (access_model whitelist,
# persist_items true) so only the account's own devices read them, and all
# four namespaces are in our caps with +notify, beside urn:xmpp:pte:0 and
# urn:tacky:sealed:1 (XEP-0477 §5: the wrapper and the mechanism we
# speak). All four are read once on <Ready>; this device's drafts key is
# published after the keys node answers, or when OMEMO makes its identity
# (omemo <IdentityReady>).
#
# The mute policy itself lives in the notify module (per chat: muted,
# mentions, until); this module mirrors every explicit policy in the
# account's settings (key chatsync_mutes) so an offline start knows it, and
# republishes the list whenever notify <Settings> reports a change that did
# not come from PEP.
#
# Drafts live in the account's settings (key draft:<chat jid>, a {ts text}
# list) and in memory; `message send` clears a chat's draft. A server
# without PEP, or one that cannot keep a node private (no publish-options),
# leaves them on this device: nothing is published or retracted there, and
# that is logged once a connection, never per draft and never with its text.
#
# Internal, for tagsync.tcl, chatpinsync.tcl and pubsub.tcl (openItem /
# encryptItem):
#   $client chatsync sealFor $what $node $itemId $ts $text -> PTE node or ""
#   $client chatsync pteEnvelope $encNode   -> the <sealed/>, or an error
#   $client chatsync openPte $node $itemId $encNode -> {ts text}, or an error
#   $client chatsync openSealed $context $ts $node -> text, or an error
#       (errorcode {CHATSYNC REFUSED} or {CHATSYNC UNREADABLE})
#
# Verbs (also reachable as `chats mute|unmute|draft|drafts`, chats.tcl):
#   tacky chatsync mute    -acc A -jid J ?-until never|<seconds>|<RFC3339>?
#   tacky chatsync unmute  -acc A -jid J
#   tacky chatsync draft   -acc A -jid J -text T     ("" retracts)
#   tacky chatsync drafts  -acc A                    -> {jid {text T ts TS}}
#   tacky chatsync pin_message   -acc A -jid J -timestamp TS
#   tacky chatsync unpin_message -acc A -jid J -timestamp TS
#   tacky chatsync pinned_messages -acc A -jid J
#       -> [{id ID at SECS timestamp TS}...] in pinning order, TS 0 for a
#          message not stored here (yet)
#
# Events:
#   chats <Draft> -jid J -text T -ts TS   (T "" and TS 0 when the draft went)
#   chats <PinnedMessages> -jid J -pins L  (L as pinned_messages answers)
#   (mute changes arrive as notify <Settings>, NOTIFY.md 2)

snit::type tacky_chatsync {
    option -client -readonly yes

    typevariable NS_MUTE  urn:tacky:mute:0
    typevariable NS_DRAFT urn:tacky:drafts:0
    typevariable NS_SEALED urn:tacky:drafts:1
    typevariable NS_SEALED1 urn:tacky:sealed:1
    typevariable NS_PTE urn:xmpp:pte:0
    typevariable NS_KEYS urn:tacky:drafts-keys:0
    typevariable NS_PINS urn:tacky:pins:0
    typevariable PINS_KEY chatsync_pins
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable MUTE_ITEM current
    typevariable MUTES_KEY chatsync_mutes

    variable client
    # chat_jid -> {muted M mentions N until U}, U "" | never | epoch seconds
    variable Mutes {}
    # chat_jid -> {text T ts TS} (TS: microseconds)
    variable Drafts {}
    # chat_jid -> [{id ID at SECS}...], in pinning order (NS_PINS)
    variable Pins {}
    # chat_jid -> when this device cleared the chat's draft (microseconds):
    # our own publish of it may still come back as a PEP event after the
    # clear, or be read back from the node at the next connect when the
    # retraction did not reach the server, and must not bring it back
    # (ApplyDraftItem). Kept in the account's settings (draft_cleared:J)
    # beside the drafts, so a restart in between does not forget it.
    variable Cleared {}
    # 1 while a remote list is being applied: notify <Settings> then must
    # not republish what was just read.
    variable Applying 0
    # 1 once this connection logged that the server keeps nothing private.
    variable NoPepLogged 0
    # 1 once this connection logged that drafts stay here for want of an
    # OMEMO identity.
    variable NoSealLogged 0
    # 1 once this connection logged that the mute list and the pins went
    # out in clear for want of an OMEMO identity.
    variable PlainLogged 0
    # 1 once this connection logged a plaintext (urn:tacky:drafts:0)
    # item ignored.
    variable LegacyLogged 0
    # device -> {pub P sig S}: the drafts keys our keys node holds, raw
    # bytes, as read; checked each time a draft is sealed (SealRecipients).
    variable DraftKeys {}
    # This device's drafts keypair once read or made (DraftKeypair).
    variable KeyPair ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS_MUTE -own-only [mymethod OnMuteEvent]
        $client pubsub handler $NS_DRAFT -own-only [mymethod OnDraftEvent]
        $client pubsub handler $NS_KEYS -own-only [mymethod OnKeysEvent]
        $client pubsub handler $NS_PINS -own-only [mymethod OnPinsEvent]
        $client caps addFeature $NS_PINS+notify
        $client caps addFeature $NS_MUTE+notify
        $client caps addFeature $NS_DRAFT+notify
        $client caps addFeature $NS_KEYS+notify
        # XEP-0477: we read and write PTE items, under our own mechanism.
        $client caps addFeature $NS_PTE
        $client caps addFeature $NS_SEALED1
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self omemo:<IdentityReady> [mymethod PublishOwnKey]
        $client bus subscribe $self notify:<Settings> [mymethod OnSettings]
        $self Load
    }

    destructor {
        catch {$client pubsub unhandler $NS_MUTE}
        catch {$client pubsub unhandler $NS_DRAFT}
        catch {$client pubsub unhandler $NS_KEYS}
        catch {$client pubsub unhandler $NS_PINS}
        catch {$client bus unsubscribe $self}
    }

    # -- persistence ----------------------------------------------------

    method Load {} {
        set Mutes {}
        set Drafts {}
        set Cleared {}
        set raw [$client setting get -key $MUTES_KEY]
        if {$raw ne "" && ![catch {dict size $raw}]} { set Mutes $raw }
        set Pins {}
        set raw [$client setting get -key $PINS_KEY]
        if {$raw ne "" && ![catch {dict size $raw}]} { set Pins $raw }
        foreach key [$client setting list] {
            if {[string match "draft_cleared:*" $key]} {
                set val [$client setting get -key $key]
                if {[string is wide -strict $val]} {
                    dict set Cleared [string range $key 14 end] $val
                }
                continue
            }
            if {![string match "draft:*" $key]} continue
            set jid [string range $key 6 end]
            set val [$client setting get -key $key]
            if {[llength $val] != 2} continue
            dict set Drafts $jid [dict create ts [lindex $val 0] text [lindex $val 1]]
        }
        # The mirror is the offline truth for the policy the notify module
        # keeps in the message store; a policy set on another device while
        # this one was offline is applied at the next PEP read.
        set Applying 1
        dict for {jid pol} $Mutes {
            catch {
                $client notify set -chat $jid -muted [dict get $pol muted] \
                    -mentions [dict get $pol mentions] -until [dict get $pol until]
            }
        }
        set Applying 0
    }

    method SaveMutes {} {
        $client setting set -key $MUTES_KEY -value $Mutes
    }

    # The clear's stamp, or none ("" is how a setting goes).
    method SaveCleared {jid} {
        $client setting set -key draft_cleared:$jid \
            -value [expr {[dict exists $Cleared $jid] ? [dict get $Cleared $jid] : ""}]
    }

    method SaveDraft {jid} {
        if {[dict exists $Drafts $jid]} {
            set d [dict get $Drafts $jid]
            $client setting set -key draft:$jid \
                -value [list [dict get $d ts] [dict get $d text]]
        } else {
            $client setting set -key draft:$jid -value ""
        }
    }

    # -- ready: read both nodes ------------------------------------------

    method OnReady {args} {
        set NoPepLogged 0
        set NoSealLogged 0
        set PlainLogged 0
        set LegacyLogged 0
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS_KEYS
        }] -command [mymethod OnKeysResult]
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS_MUTE
        }] -command [mymethod OnMuteResult]
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS_DRAFT
        }] -command [mymethod OnDraftResult]
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS_PINS
        }] -command [mymethod OnPinsResult]
    }

    # -- pinned messages -------------------------------------------------

    # The id a message of the chat is pinned by: what every device of the
    # account can find it by (the server's stanza-id first).
    method PinId {jid ts} {
        set row [$client message messagestore rowAt $jid $ts]
        if {$row eq ""} {
            return -code error -errorcode {CHATSYNC NO_MESSAGE} "no message at $ts in $jid"
        }
        foreach k {server_id origin_id own_id} {
            if {[dict get $row $k] ne ""} { return [dict get $row $k] }
        }
        return -code error -errorcode {CHATSYNC NO_ID} "the message at $ts in $jid has no id to pin it by"
    }

    tackymethod pin_message {args} {
        set jid [dict get $args -jid]
        set id [$self PinId $jid [dict get $args -timestamp]]
        set list [dict getdef $Pins $jid {}]
        foreach p $list { if {[dict get $p id] eq $id} { return [$self pinned_messages -jid $jid] } }
        lappend list [dict create id $id at [clock seconds]]
        dict set Pins $jid $list
        $self PinsChanged [list $jid] 1
        return [$self pinned_messages -jid $jid]
    }

    tackymethod unpin_message {args} {
        set jid [dict get $args -jid]
        set ts [dict get $args -timestamp]
        # Every id the message goes by: a pin from another device may name
        # it by one this device would not have chosen.
        set row [$client message messagestore rowAt $jid $ts]
        set ids {}
        if {$row ne ""} {
            foreach k {server_id origin_id own_id} {
                if {[dict get $row $k] ne ""} { lappend ids [dict get $row $k] }
            }
        }
        set before [dict getdef $Pins $jid {}]
        set after [lmap p $before {
            if {[dict get $p id] in $ids
                    || [$client message messagestore resolveTargetTs $jid [dict get $p id]] eq $ts} continue
            set p
        }]
        if {[llength $after] != [llength $before]} {
            if {[llength $after]} { dict set Pins $jid $after } else { dict unset Pins $jid }
            $self PinsChanged [list $jid] 1
        }
        return [$self pinned_messages -jid $jid]
    }

    tackymethod pinned_messages {args} {
        set jid [dict get $args -jid]
        set out {}
        foreach p [dict getdef $Pins $jid {}] {
            set ts [$client message messagestore resolveTargetTs $jid [dict get $p id]]
            lappend out [dict create id [dict get $p id] at [dict get $p at] \
                timestamp [expr {$ts eq "" ? 0 : $ts}]]
        }
        return $out
    }

    # Kept, published when the change is ours, and told for each chat.
    method PinsChanged {jids publish} {
        $client setting set -key $PINS_KEY -value $Pins
        if {$publish} { $self PublishPins }
        foreach jid $jids {
            $client emit chats <PinnedMessages> -jid $jid -pins [$self pinned_messages -jid $jid]
        }
    }

    method PublishPins {} {
        set node [j pins -ns $NS_PINS {
            dict for {jid list} $Pins {
                j chat -jid $jid {
                    foreach p $list {
                        j message -id [dict get $p id] -at [EpochToRfc3339 [dict get $p at]]
                    }
                }
            }
        }]
        set payload [$self StatePayloadOut $NS_PINS $node]
        $client pubsub publishPrivate $NS_PINS [j item -id $MUTE_ITEM { j #as-is $payload }] \
            [PrivateOptions 1] [mymethod OnPublishResult pins]
    }

    method OnPinsResult {stanza} {
        if {[xsearch $stanza -get @type] eq "error"} return
        xsearch $stanza pubsub items item -script itemNode {
            $self ApplyPinsItem $itemNode
        }
    }

    method OnPinsEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        set eventNode [lindex $eventNodes 0]
        if {[llength [xsearch $eventNode purge]] || [llength [xsearch $eventNode delete]]} {
            $self ApplyPinsItem {}
            return
        }
        xsearch $eventNode items item -script itemNode {
            $self ApplyPinsItem $itemNode
        }
    }

    # The remote list is the truth, as the mute list's is; every chat
    # whose pins moved is told.
    method ApplyPinsItem {itemNode} {
        set pinsNode ""
        if {$itemNode ne ""} {
            lassign [$self StatePayloadIn $NS_PINS $itemNode pins "the pins list"] status pinsNode
            if {$status ne "apply"} return
        }
        set remote {}
        if {$pinsNode ne ""} {
            xsearch $pinsNode chat -script chatNode {
                set jid [xsearch $chatNode -get @jid]
                if {![IsChatJid $jid]} continue
                set list {}
                xsearch $chatNode message -script m {
                    set id [xsearch $m -get @id]
                    if {$id eq ""} continue
                    set at 0
                    catch {set at [Rfc3339ToEpoch [xsearch $m -get @at]]}
                    lappend list [dict create id $id at $at]
                }
                if {[llength $list]} { dict set remote $jid $list }
            }
        }
        set moved {}
        foreach jid [lsort -unique [concat [dict keys $Pins] [dict keys $remote]]] {
            if {[dict getdef $Pins $jid {}] ne [dict getdef $remote $jid {}]} { lappend moved $jid }
        }
        set Pins $remote
        if {[llength $moved]} { $self PinsChanged $moved 0 }
    }

    # -- mute ------------------------------------------------------------

    # Whether a policy was ever set for the chat (here or on another
    # device): notify's precedence puts it above a room's XEP-0492 setting.
    method hasPolicy {jid} { dict exists $Mutes $jid }

    # Every chat a policy was set for, rooms as room@service?join.
    method policyChats {} { dict keys $Mutes }

    tackymethod mute {args} {
        array set opts {-until never}
        array set opts $args
        set jid $opts(-jid)
        set pol [$client notify get -chat $jid]
        $client notify set -chat $jid -muted 1 -mentions [dict get $pol mentions] \
            -until [UntilToEpoch $opts(-until)]
        return [$client notify get -chat $jid]
    }

    tackymethod unmute {args} {
        array set opts $args
        set jid $opts(-jid)
        set pol [$client notify get -chat $jid]
        $client notify set -chat $jid -muted 0 -mentions [dict get $pol mentions] -until ""
        return [$client notify get -chat $jid]
    }

    # never | <seconds from now> | RFC 3339 -> never | epoch seconds
    proc UntilToEpoch {until} {
        if {$until eq "" || $until eq "never"} { return never }
        if {[string is entier -strict $until]} {
            return [expr {[clock seconds] + $until}]
        }
        return [Rfc3339ToEpoch $until]
    }

    proc Rfc3339ToEpoch {stamp} {
        if {![catch {clock scan $stamp -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1} r]} { return $r }
        if {![catch {clock scan $stamp -format "%Y-%m-%dT%H:%M:%S" -gmt 1} r]} { return $r }
        error "not an RFC 3339 time: $stamp"
    }

    proc EpochToRfc3339 {secs} {
        return [clock format $secs -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
    }

    # notify <Settings>: keep the mirror and, unless the change is the one
    # we are applying from PEP, publish the list.
    method OnSettings {args} {
        array set opts {-jid "" -muted 0 -mentions 1 -until ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        set until $opts(-until)
        if {$until ni {"" never} && ![string is entier -strict $until]} {
            catch {set until [Rfc3339ToEpoch $until]}
        }
        dict set Mutes $opts(-jid) [dict create muted [AsBool $opts(-muted)] \
            mentions [AsBool $opts(-mentions)] until $until]
        $self SaveMutes
        if {$Applying} return
        $self PublishMutes
    }

    method PublishMutes {} {
        set now [clock seconds]
        set node [j chats -ns $NS_MUTE {
            dict for {jid pol} $Mutes {
                set until [dict get $pol until]
                if {[string is entier -strict $until]} {
                    if {$until <= $now} { set until "" } else { set until [EpochToRfc3339 $until] }
                }
                if {$until eq ""} {
                    j chat -jid $jid -muted [dict get $pol muted] -mentions [dict get $pol mentions]
                } else {
                    j chat -jid $jid -muted [dict get $pol muted] -mentions [dict get $pol mentions] -until $until
                }
            }
        }]
        set payload [$self StatePayloadOut $NS_MUTE $node]
        $client pubsub publishPrivate $NS_MUTE [j item -id $MUTE_ITEM { j #as-is $payload }] \
            [PrivateOptions 1] [mymethod OnPublishResult mutes]
    }

    # The publish-options every private node carries (XEP-0223). pubsub
    # publishPrivate sends them, refuses a server that cannot keep a node
    # private, and configures a node that exists otherwise instead of
    # publishing it bare.
    proc PrivateOptions {maxItems} {
        return [list pubsub#persist_items true pubsub#max_items $maxItems \
            pubsub#send_last_published_item never pubsub#access_model whitelist]
    }

    # What goes in the item of a single-item state node (mutes, pins):
    # $payload sealed under PTE (sealFor) when this device has an OMEMO
    # identity to seal with, else $payload in clear as before -- said once a
    # connection -- so a device without OMEMO does not lose the sync.
    method StatePayloadOut {node payload} {
        set recipients [$self SealRecipients]
        if {![llength $recipients]} {
            if {!$PlainLogged} {
                set PlainLogged 1
                jlog inform "chatsync: the mute list and the pins go out unsealed: no OMEMO identity to seal them with"
            }
            return $payload
        }
        return [$self SealPte $node $MUTE_ITEM [clock microseconds] \
            [::tacky::core::xml::write $payload] $recipients]
    }

    # The payload of an item of a single-item state node as this device
    # applies it: {apply NODE} for the <$tag/> of $node's namespace the
    # item's PTE envelope opened to, or that it carries in clear (an older
    # client's, or a device's without OMEMO: read for one release); {apply
    # ""} for an item with neither (the list emptied); {skip ""} for an
    # envelope that was refused or does not open here, which changes
    # nothing (logged with one fixed reason, never the content).
    method StatePayloadIn {node itemNode tag what} {
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} {
            return [list apply [lindex [xsearch $itemNode $tag -ns $node] 0]]
        }
        if {[catch {$self openPte $node [xsearch $itemNode -get @id] $enc} r opts]} {
            if {[lindex [dict get $opts -errorcode] 1] eq "UNREADABLE"} {
                jlog debug "chatsync: $what on the server is not readable here: $r"
            } else {
                jlog inform "chatsync: $what on the server was refused: $r"
            }
            return {skip ""}
        }
        set xml [lindex $r 1]
        if {[catch {::tacky::core::xml::parse $xml} payload]
                || [dict get $payload tag] ne $tag || [dict get $payload ns] ne $node} {
            jlog inform "chatsync: $what on the server was not read: not a <$tag/> of $node"
            return {skip ""}
        }
        return [list apply $payload]
    }

    method OnPublishResult {what stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [ErrorCondition $stanza]
        # No PEP, or none we may keep private: local-only, said once.
        if {$condition in {feature-not-implemented service-unavailable}} {
            if {$NoPepLogged} return
            set NoPepLogged 1
        }
        jlog inform "chatsync: could not publish $what: $condition"
    }

    proc ErrorCondition {stanza} {
        set condition [xsearch $stanza error * -get tag]
        if {$condition eq ""} { return unknown }
        return $condition
    }

    method OnMuteResult {stanza} {
        if {[xsearch $stanza -get @type] eq "error"} return
        set found 0
        xsearch $stanza pubsub items item -script itemNode {
            set found 1
            $self ApplyMuteItem $itemNode
        }
        if {!$found} { return }
    }

    method OnMuteEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        set eventNode [lindex $eventNodes 0]
        # The list emptied or gone: every chat back to its kind's default.
        if {[llength [xsearch $eventNode purge]] || [llength [xsearch $eventNode delete]]} {
            $self ApplyMuteItem {}
            return
        }
        xsearch $eventNode items item -script itemNode {
            $self ApplyMuteItem $itemNode
        }
    }

    # The remote list is the truth: every listed chat takes its policy, and
    # a chat we listed that the remote no longer lists returns to the
    # default of its kind (a room muted with mentions, a 1:1 chat unmuted).
    # An entry whose jid is no chat JID is dropped: the list goes on to the
    # push server (push.tcl) and into the account's settings as it is.
    method ApplyMuteItem {itemNode} {
        set chatsNode ""
        if {$itemNode ne ""} {
            lassign [$self StatePayloadIn $NS_MUTE $itemNode chats "the mute list"] status chatsNode
            if {$status ne "apply"} return
        }
        set remote {}
        if {$chatsNode ne ""} {
            xsearch $chatsNode chat -script chatNode {
                set jid [xsearch $chatNode -get @jid]
                if {![IsChatJid $jid]} continue
                set until [xsearch $chatNode -get @until]
                if {$until ni {"" never}} {
                    if {[catch {set until [Rfc3339ToEpoch $until]}]} { set until "" }
                }
                dict set remote $jid [dict create \
                    muted [AsBool [xsearch $chatNode -get @muted]] \
                    mentions [AsBool [xsearch $chatNode -get @mentions]] \
                    until $until]
            }
        }
        set Applying 1
        dict for {jid pol} $remote {
            $client notify set -chat $jid -muted [dict get $pol muted] \
                -mentions [dict get $pol mentions] -until [dict get $pol until]
        }
        foreach jid [dict keys $Mutes] {
            if {[dict exists $remote $jid]} continue
            set room [string match {*\?join} $jid]
            $client notify set -chat $jid -muted $room -mentions 1 -until ""
            dict unset Mutes $jid
        }
        set Applying 0
        set Mutes $remote
        $self SaveMutes
    }

    # -- drafts ----------------------------------------------------------

    tackymethod draft {args} {
        array set opts {-text ""}
        array set opts $args
        set jid $opts(-jid)
        if {$opts(-text) eq ""} {
            $self ClearDraft $jid 1
            return
        }
        if {[dict exists $Drafts $jid]
                && [dict get $Drafts $jid text] eq $opts(-text)} return
        set ts [clock microseconds]
        if {[dict exists $Cleared $jid]} {
            dict unset Cleared $jid
            $self SaveCleared $jid
        }
        dict set Drafts $jid [dict create ts $ts text $opts(-text)]
        $self SaveDraft $jid
        $client emit chats <Draft> -jid $jid -text $opts(-text) -ts $ts
        $self PublishDraft $jid $ts $opts(-text)
    }

    # Sealed to our own devices, or not published at all: never in clear.
    # The plaintext is the draft as the first clients wrote it in clear,
    # <draft xmlns='urn:tacky:drafts:0' ts usec><body/></draft>.
    method PublishDraft {jid ts text} {
        set xml [::tacky::core::xml::write [j draft -ns $NS_DRAFT \
            -ts [EpochToRfc3339 [expr {$ts / 1000000}]] -usec [expr {$ts % 1000000}] {
                j body -body $text
            }]]
        set sealed [$self sealFor drafts $NS_DRAFT $jid $ts $xml]
        if {$sealed eq ""} return
        $client pubsub publishPrivate $NS_DRAFT [j item -id $jid { j #as-is $sealed }] \
            [PrivateOptions max] [mymethod OnPublishResult "draft $jid"]
    }

    tackymethod drafts {args} {
        return $Drafts
    }

    # {text T ts TS} or {} -- what the chat list puts on the row.
    method draftFor {jid} {
        if {![dict exists $Drafts $jid]} { return {} }
        return [dict get $Drafts $jid]
    }

    # message send: the draft went with the message. Retracts on the
    # server only when there was one to retract.
    method clearDraft {jid} {
        $self ClearDraft $jid 1
    }

    method ClearDraft {jid retract} {
        if {![dict exists $Drafts $jid]} return
        dict unset Drafts $jid
        if {$retract} {
            dict set Cleared $jid [clock microseconds]
            $self SaveCleared $jid
        }
        $self SaveDraft $jid
        $client emit chats <Draft> -jid $jid -text "" -ts 0
        if {!$retract} return
        # A server without PEP holds no draft to retract.
        if {[$client pubsub pep] eq "unsupported"} return
        $client iq request -type set -command [mymethod OnPublishResult "retract $jid"] -payload \
            [j pubsub -ns $NS_PUBSUB {
                j retract -node $NS_DRAFT -notify true {
                    j item -id $jid
                }
            }]
    }

    method OnDraftResult {stanza} {
        if {[xsearch $stanza -get @type] eq "error"} return
        xsearch $stanza pubsub items item -script itemNode {
            $self ApplyDraftItem $itemNode
        }
    }

    method OnDraftEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        set eventNode [lindex $eventNodes 0]
        # The node emptied or gone: no chat has a draft on the server now.
        if {[llength [xsearch $eventNode purge]] || [llength [xsearch $eventNode delete]]} {
            foreach jid [dict keys $Drafts] { $self ClearDraft $jid 0 }
            return
        }
        xsearch $eventNode items item -script itemNode {
            $self ApplyDraftItem $itemNode
        }
        xsearch $eventNode items retract -script retractNode {
            set jid [xsearch $retractNode -get @id]
            if {$jid eq ""} continue
            $self ClearDraft $jid 0
        }
    }

    # A remote draft wins when it is newer than the local one (last writer
    # wins across devices, NOTIFY.md 3), once it proves to be one of our
    # own devices' (VerifyDraft) and opens here (OpenDraft). Nothing is
    # read in clear: the plaintext item older clients wrote is ignored.
    method ApplyDraftItem {itemNode} {
        set jid [xsearch $itemNode -get @id]
        if {![IsChatJid $jid]} {
            # Another node's seal (tagsync.tcl's tags list) planted under
            # its context: said without the id, which the server chose.
            if {[string match -nocase urn:* $jid]} {
                jlog inform "chatsync: a draft item under a urn: id was refused: not a chat"
            }
            return
        }
        # The PTE envelope (this release on), else the sealed <draft/> of
        # urn:tacky:drafts:1 (v0.9.9-alpha3 and alpha4), read for one
        # release: the context is {node chat} for the one, the chat for
        # the other.
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc ne ""} {
            if {[catch {$self pteEnvelope $enc} draftNode]} {
                jlog inform "chatsync: draft for $jid refused: $draftNode"
                return
            }
            set context [list $NS_DRAFT $jid]
        } else {
            set drafts [xsearch $itemNode draft -ns $NS_SEALED]
            if {[llength $drafts] == 0} {
                if {[llength [xsearch $itemNode draft -ns $NS_DRAFT]] && !$LegacyLogged} {
                    set LegacyLogged 1
                    jlog inform "chatsync: a plaintext draft item ($NS_DRAFT, an older client's) was ignored: only sealed and signed drafts are read"
                }
                return
            }
            set draftNode [lindex $drafts 0]
            set context $jid
        }
        set ts [::xmpp::client::drafts::stampOf $draftNode]
        # Ours when not older: an equal stamp is our own publish coming back.
        if {[dict exists $Drafts $jid] && [dict get $Drafts $jid ts] >= $ts} return
        # Not newer than our own clear: the echo of a draft we have since
        # sent or emptied, still on its way when the clear went out.
        if {[dict exists $Cleared $jid] && [dict get $Cleared $jid] >= $ts} return
        set h [$self OmemoHandle]
        if {$h eq ""} {
            jlog debug "chatsync: draft for $jid not readable here: no OMEMO identity"
            return
        }
        if {[catch {$self VerifyDraft $h $context $ts $draftNode} reason]} {
            # Not signed by a device of ours that OMEMO trusts: whoever can
            # write the node (the server, holding every drafts key) may
            # have sealed it to us. One of VerifyDraft's fixed reasons.
            jlog inform "chatsync: draft for $jid refused: $reason"
            return
        }
        if {[catch {$self OpenDraft $h $context $ts $draftNode} text]} {
            # Not sealed to this device (it joined later, or its key was
            # not trusted yet), or altered: the draft stays as it is. The
            # error is one of OpenDraft's fixed reasons, never the text.
            jlog debug "chatsync: draft for $jid not readable here: $text"
            return
        }
        if {$enc ne ""} {
            # Under PTE the plaintext is the <draft/> of drafts:0; its own
            # stamp is not read, the sealed (and signed) one is.
            if {[catch {::tacky::core::xml::parse $text} inner]
                    || [dict get $inner tag] ne "draft" || [dict get $inner ns] ne $NS_DRAFT} {
                jlog inform "chatsync: draft for $jid was not read: not a <draft/> of $NS_DRAFT"
                return
            }
            set text [xsearch $inner body -get body]
        }
        if {[dict exists $Cleared $jid]} {
            dict unset Cleared $jid
            $self SaveCleared $jid
        }
        if {$text eq ""} {
            $self ClearDraft $jid 0
            return
        }
        dict set Drafts $jid [dict create ts $ts text $text]
        $self SaveDraft $jid
        $client emit chats <Draft> -jid $jid -text $text -ts $ts
    }

    # -- the envelope, for other private nodes ---------------------------

    # The PTE item payload for $text in item $itemId of $node (drafts,
    # tags.tcl's list, mutes, pins): <encrypted xmlns='urn:xmpp:pte:0'
    # by='<account>' type='urn:tacky:sealed:1'> around the <sealed/>
    # envelope, sealed to this device and every own device a draft is
    # sealed to and signed by this device's OMEMO identity, stamped $ts
    # (microseconds), with {$node $itemId} as its context so it opens only
    # there; "" when there is no OMEMO identity to seal with (logged once a
    # connection, by the caller's name $what).
    method sealFor {what node itemId ts text} {
        set recipients [$self SealRecipients]
        if {![llength $recipients]} {
            if {!$NoSealLogged} {
                set NoSealLogged 1
                jlog inform "chatsync: $what stay on this device: no OMEMO identity to seal them with"
            }
            return ""
        }
        return [$self SealPte $node $itemId $ts $text $recipients]
    }

    method SealPte {node itemId ts text recipients} {
        set h [$self OmemoHandle]
        return [::xmpp::client::pte::wrap [jid bare [$h account_jid]] $NS_SEALED1 \
            [::xmpp::client::drafts::seal [list $node $itemId] $ts $text $recipients $h $NS_SEALED1]]
    }

    # The <sealed/> inside a PTE element of one of our nodes, once the
    # wrapper is well formed, says it was published by this account (`by`,
    # whatever the server put in the event's from) and names our mechanism;
    # an error with one fixed reason otherwise (errorcode {CHATSYNC
    # REFUSED}). A mechanism this node is not read under -- an OMEMO 2
    # item, which a device can open only once -- is refused the same way.
    method pteEnvelope {encNode} {
        if {[catch {::xmpp::client::pte::unwrap $encNode} w]} {
            return -code error -errorcode {CHATSYNC REFUSED} "malformed PTE element: $w"
        }
        set me [jid norm [jid bare [$client cget -jid]]]
        if {[catch {jid norm [dict get $w by]} by] || $by ne $me} {
            return -code error -errorcode {CHATSYNC REFUSED} "published by another account"
        }
        if {[dict get $w type] ne $NS_SEALED1} {
            return -code error -errorcode {CHATSYNC REFUSED} \
                "encrypted with a mechanism this node is not read under"
        }
        set inner [dict get $w inner]
        if {[dict get $inner tag] ne "sealed" || [dict get $inner ns] ne $NS_SEALED1} {
            return -code error -errorcode {CHATSYNC REFUSED} "no <sealed/> of $NS_SEALED1"
        }
        return $inner
    }

    # {ts text}: the PTE item payload sealFor made for item $itemId of
    # $node (here or on another own device), checked (pteEnvelope),
    # verified and opened (openSealed). An error with one fixed reason
    # otherwise, never the text.
    method openPte {node itemId encNode} {
        set sealed [$self pteEnvelope $encNode]
        set ts [::xmpp::client::drafts::stampOf $sealed]
        return [list $ts [$self openSealed [list $node $itemId] $ts $sealed]]
    }

    # The text of a sealed envelope: a <sealed/> of a PTE item ($context
    # {node itemId}) or a <draft/> of urn:tacky:drafts:1 still on a
    # server ($context the node's namespace, as tags.tcl's list was sealed
    # in v0.9.9-alpha4). Verified first (VerifyDraft: signed by a device of
    # ours OMEMO would encrypt to; errorcode {CHATSYNC REFUSED}), then
    # opened with this device's key ({CHATSYNC UNREADABLE}, as for no
    # OMEMO identity here). An error with one of their fixed reasons
    # otherwise, never the text.
    #
    # $signer `verified` asks more of the signer: this device, or one of
    # ours the user verified ({CHATSYNC UNVERIFIED} for one OMEMO would
    # merely encrypt to). For what changes OMEMO itself (trust decisions,
    # a chat's encryption): our device list is the server's to serve, and
    # under blind trust a device it adds is one OMEMO encrypts to, so that
    # alone would let the server decide them.
    method openSealed {context ts node {signer usable}} {
        set h [$self OmemoHandle]
        if {$h eq ""} {
            return -code error -errorcode {CHATSYNC UNREADABLE} "no OMEMO identity"
        }
        if {[catch {$self VerifyDraft $h $context $ts $node} r]} {
            return -code error -errorcode {CHATSYNC REFUSED} $r
        }
        if {$signer eq "verified" && $r != [$h device_id] && ![OwnDeviceVerified $h [$h account_jid] $r]} {
            return -code error -errorcode {CHATSYNC UNVERIFIED} \
                "signed by a device of ours the user has not verified"
        }
        if {[catch {$self OpenDraft $h $context $ts $node} r]} {
            return -code error -errorcode {CHATSYNC UNREADABLE} $r
        }
        return $r
    }

    # -- drafts: the keys they are sealed to ------------------------------

    # The omemo module, which signs and checks as this device (omemo
    # handle); "" while there is no identity (or no OMEMO).
    method OmemoHandle {} {
        if {[catch {$client omemo handle} h]} { return "" }
        return $h
    }

    # {priv pub}: this device's drafts key, made on first use.
    method DraftKeypair {} {
        if {$KeyPair eq ""} {
            set KeyPair [::xmpp::client::keypair::ensure $client chatsync \
                drafts_private_key drafts_public_key]
        }
        return $KeyPair
    }

    # {device pub} for every device a draft is sealed to now: this one, and
    # each own device whose published key carries a valid signature by the
    # identity OMEMO holds for it and that OMEMO would encrypt to. Empty
    # without an OMEMO identity.
    method SealRecipients {} {
        set h [$self OmemoHandle]
        if {$h eq ""} { return {} }
        set acc [$h account_jid]
        set own [$h device_id]
        set out [list [list $own [lindex [$self DraftKeypair] 1]]]
        dict for {dev entry} $DraftKeys {
            if {$dev == $own} continue
            set msg [::xmpp::client::drafts::keyMessage $acc $dev [dict get $entry pub]]
            if {[catch {$h verify $acc $dev \
                    $msg [dict get $entry sig]} verdict] || $verdict ne "ok"} continue
            if {![OwnDeviceTrusted $h $acc $dev]} continue
            lappend out [list $dev [dict get $entry pub]]
        }
        return $out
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

    # Whether $dev, a device of ours, is one the user verified: trusted, not
    # by blind trust, under the key it was verified with (trust_list's
    # `verified`).
    proc OwnDeviceVerified {h acc dev} {
        foreach row [$h trust_list -jid $acc] {
            if {[dict get $row device] == $dev} { return [dict get $row verified] }
        }
        return 0
    }

    proc OwnVerified {h acc} {
        foreach row [$h trust_list -jid $acc] {
            if {[dict get $row trust] eq "trusted"} { return 1 }
        }
        return 0
    }

    # The device of ours that signed a sealed draft, once its signature
    # verifies under the identity OMEMO holds for that device and OMEMO
    # would encrypt to it (this device, or OwnDeviceTrusted); an error
    # naming one fixed reason otherwise, never the text.
    method VerifyDraft {h context ts draftNode} {
        set acc [$h account_jid]
        lassign [::xmpp::client::drafts::signature $acc $context $ts $draftNode] dev msg sig
        if {[catch {$h verify $acc $dev $msg $sig} verdict]
                || $verdict ne "ok"} {
            error "the signature does not verify under a device of ours"
        }
        if {$dev != [$h device_id] && ![OwnDeviceTrusted $h $acc $dev]} {
            error "signed by a device of ours that is not trusted"
        }
        return $dev
    }

    # The text of a sealed draft, opened with this device's key; an error
    # when there is no key for this device or the item does not open.
    method OpenDraft {h context ts draftNode} {
        ::xmpp::client::drafts::open $context $ts $draftNode [$h device_id] \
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
    }

    # One device's key as published; its signature is checked when a draft
    # is sealed, against the identity OMEMO holds for that device then.
    method ApplyKeyItem {itemNode} {
        set id [xsearch $itemNode -get @id]
        set keyNode [lindex [xsearch $itemNode key -ns $NS_KEYS] 0]
        if {$keyNode eq "" || ![::xmpp::client::drafts::isDeviceId $id]
                || [xsearch $keyNode -get @device] ne $id} return
        if {[catch {
            set pub [binary decode base64 -strict [xsearch $keyNode pub -get body]]
            set sig [binary decode base64 -strict [xsearch $keyNode sig -get body]]
        }] || [string length $pub] != 32 || [string length $sig] != 64} return
        dict set DraftKeys $id [dict create pub $pub sig $sig]
    }

    # Publishes this device's drafts key, signed by its OMEMO identity,
    # unless the node already holds exactly that. The items this
    # installation published under an earlier device id (an identity
    # renewed, omemo.tcl RenewIdentity) are retracted (RetireOwnKeys).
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
                    [::xmpp::client::drafts::keyMessage $acc $dev $pub] [dict get $have sig]] eq "ok"} return
        }
        set sig [$h sign [::xmpp::client::drafts::keyMessage $acc $dev $pub]]
        dict set DraftKeys $dev [dict create pub $pub sig $sig]
        $client pubsub publishPrivate $NS_KEYS [j item -id $dev {
            j key -ns $NS_KEYS -device $dev {
                j pub -body [binary encode base64 $pub]
                j sig -body [binary encode base64 $sig]
            }
        }] [PrivateOptions max] [mymethod OnPublishResult "drafts key"]
    }

    # The device ids this installation published a drafts key under, kept
    # in the account's store (chatsync drafts_key_devices). Every one but
    # $dev, the identity's now, is an identity this device no longer holds:
    # its item is retracted, or other devices would go on sealing drafts to
    # a key whose owner is gone. An id is forgotten once the server has
    # answered its retraction (an error too: there was nothing to retract,
    # or it never will be); a timeout leaves it for the next publish.
    method OwnKeyDevices {} {
        set raw [[$client store] module_get_text [$client account_id] chatsync drafts_key_devices]
        lmap d $raw { if {![::xmpp::client::drafts::isDeviceId $d]} continue; set d }
    }

    method SaveOwnKeyDevices {devs} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] chatsync drafts_key_devices [lsort -unique -integer $devs]]]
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
            jlog debug "chatsync: retracting the drafts key of device $old: $cond"
        }
        set devs [$self OwnKeyDevices]
        set i [lsearch -exact $devs $old]
        if {$i < 0} return
        $self SaveOwnKeyDevices [lreplace $devs $i $i]
    }

    # A chat's JID as the chat list keys it: a contact or a room PM (a JID),
    # or a room (its JID with ?join). Never a urn: (a domain may hold ':'),
    # the context other nodes seal under in a chat's place (sealFor).
    # chatpinsync.tcl reads its list's entries by it too.
    proc IsChatJid {id} {
        regsub {\?join$} $id {} bare
        expr {$bare ne "" && ![string match -nocase urn:* $bare] && [jid valid $bare]}
    }

    proc AsBool {value} {
        return [expr {$value in {1 true yes on}}]
    }
}

# The drafts' cipher, apart from the module so a test can play another
# device of the account with it. One cipher, two envelopes, told apart by
# the element's namespace:
#   urn:tacky:drafts:1  <draft/>, the context a chat JID (drafts as
#       v0.9.9-alpha3 and alpha4 published them) or a node namespace (the
#       tags list as alpha4 published it); read for one release, never
#       written any more.
#   urn:tacky:sealed:1  <sealed/>, the PTE mechanism (pte.tcl): the
#       context {node itemId}, so an item opens only in the node and under
#       the id it was sealed for.
# The namespace leads the associated data, the signed message and the key
# label, so an envelope of one kind can never be read as the other.
namespace eval ::xmpp::client::drafts {
    variable NS_SEALED urn:tacky:drafts:1
    variable NS_SEALED1 urn:tacky:sealed:1
    variable NS_KEYS urn:tacky:drafts-keys:0
    variable LABEL "urn:tacky:drafts:1 key"
    variable LABEL1 "urn:tacky:sealed:1 key"
}

# What a device's OMEMO identity signs to vouch for its drafts key.
proc ::xmpp::client::drafts::keyMessage {acc dev pub} {
    variable NS_KEYS
    return [binary format a*ca*cIa* $NS_KEYS 0 [encoding convertto utf-8 $acc] 0 $dev $pub]
}

# The envelope namespace of a sealed node, or an error for any other node.
proc ::xmpp::client::drafts::kindOf {node} {
    variable NS_SEALED
    variable NS_SEALED1
    set ns [expr {[dict exists $node ns] ? [dict get $node ns] : ""}]
    if {$ns ni [list $NS_SEALED $NS_SEALED1]} { error "not a sealed envelope" }
    return $ns
}

# The context as the associated data and the signature carry it: under
# drafts:1 the chat (or node namespace) in UTF-8; under sealed:1 the node
# namespace, 0x00, the item id.
proc ::xmpp::client::drafts::contextBytes {ns context} {
    variable NS_SEALED
    if {$ns eq $NS_SEALED} { return [encoding convertto utf-8 $context] }
    if {[llength $context] != 2} { error "the context is {node itemId}" }
    lassign $context node id
    return [binary format a*ca* [encoding convertto utf-8 $node] 0 [encoding convertto utf-8 $id]]
}

proc ::xmpp::client::drafts::label {ns} {
    variable NS_SEALED
    variable LABEL
    variable LABEL1
    expr {$ns eq $NS_SEALED ? $LABEL : $LABEL1}
}

proc ::xmpp::client::drafts::aad {context ts {ns ""}} {
    variable NS_SEALED
    if {$ns eq ""} { set ns $NS_SEALED }
    return [binary format a*ca*ca* $ns 0 [contextBytes $ns $context] 0 $ts]
}

# What the publishing device's OMEMO identity signs over a sealed envelope:
# the account, the device, the context and the stamp, then every byte the
# item carries (the IV, the ciphertext, each recipient's id and sealed key
# in order), each variable part with its length in front so no two inputs
# read the same. $keys: {rid wrapped} per <key/>, raw bytes.
proc ::xmpp::client::drafts::sigMessage {acc dev context ts iv ct keys {ns ""}} {
    variable NS_SEALED
    if {$ns eq ""} { set ns $NS_SEALED }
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
proc ::xmpp::client::drafts::isDeviceId {id} {
    expr {[regexp {^[1-9][0-9]{0,9}$} $id] && $id <= 0x7fffffff}
}

# The microsecond stamp a sealed envelope carries (ts, whole seconds in
# RFC 3339, and usec), 0 when it has none.
proc ::xmpp::client::drafts::stampOf {node} {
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
# answers account_jid, device_id and sign): a <draft/> of
# urn:tacky:drafts:1 by default (what the tests play older devices
# with), a <sealed/> of urn:tacky:sealed:1 when $ns says so.
proc ::xmpp::client::drafts::seal {context ts text recipients h {ns ""}} {
    variable NS_SEALED
    if {$ns eq ""} { set ns $NS_SEALED }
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
    set tag [expr {$ns eq $NS_SEALED ? "draft" : "sealed"}]
    return [j $tag -ns $ns -ts [clock format [expr {$ts / 1000000}] \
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
proc ::xmpp::client::drafts::signature {acc context ts draftNode} {
    set ns [kindOf $draftNode]
    set sigNode [lindex [xsearch $draftNode sig] 0]
    if {$sigNode eq ""} { error "not signed" }
    set dev [xsearch $sigNode -get @by]
    set payload [lindex [xsearch $draftNode payload] 0]
    set keys {}
    if {![isDeviceId $dev] || $payload eq "" || [catch {
        set sig [binary decode base64 -strict [xsearch $sigNode -get body]]
        set iv [binary decode base64 -strict [xsearch $payload -get @iv]]
        set ct [binary decode base64 -strict [xsearch $payload -get body]]
        xsearch $draftNode key -script keyNode {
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

# The text of a sealed envelope for device $dev holding the drafts private
# key $priv; an error when no key is for $dev or anything fails to open.
proc ::xmpp::client::drafts::open {context ts draftNode dev priv} {
    set ns [kindOf $draftNode]
    set wrapped ""
    xsearch $draftNode key -script keyNode {
        if {$wrapped eq "" && [xsearch $keyNode -get @rid] eq $dev} {
            set wrapped [xsearch $keyNode -get body]
        }
    }
    if {$wrapped eq ""} { error "no key for this device" }
    set payload [lindex [xsearch $draftNode payload] 0]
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
