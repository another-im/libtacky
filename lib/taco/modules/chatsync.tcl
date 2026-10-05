# taco_chatsync - what a chat's other devices should know: the mute policy
# and the draft, synced through two private PEP nodes (NOTIFY.md 1-3).
#
# Neither has a XEP, so both namespaces are ours and said so (ROBOTS.md 7):
#
#   urn:libtacky:mute:0    one item, id `current`, the whole list each time:
#       <chats xmlns='urn:libtacky:mute:0'>
#         <chat jid='J' muted='0|1' mentions='0|1' until='never|RFC3339'/>...
#       </chats>
#     A chat that is not listed has the default policy (a room starts muted
#     with mentions on, a 1:1 chat unmuted -- messagestore notifyPolicy).
#     Last writer wins; the list is small.
#   urn:libtacky:drafts:0  the drafts node: one item per chat, id = the chat JID.
#     What this device publishes there is sealed, so only the account's own
#     devices read it (the server and anyone it shows the node to do not),
#     and signed, so only one of them can have written it:
#       <draft xmlns='urn:libtacky:drafts:1' ts='RFC3339' usec='N'>
#         <payload iv='B64'>B64 of AES-256-GCM(body) || tag</payload>
#         <key rid='DEVICE'>B64 of the content key sealed to DEVICE</key>...
#         <sig by='DEVICE'>B64 XEdDSA signature by DEVICE's OMEMO identity</sig>
#       </draft>
#     The signature (::taco::drafts::sigMessage) is over
#       "urn:libtacky:drafts:1" 0x00 <account bare JID> 0x00
#         <signing device id, 4 bytes big-endian> <chat> 0x00
#         <stamp in microseconds, decimal> 0x00
#       and then, each with a 4-byte big-endian length in front: the IV,
#       the ciphertext, the number of <key/>s, and for each <key/> in order
#       its rid (4 bytes big-endian) and its sealed key
#     so neither the chat, the stamp, the text nor the recipients can be
#     moved, altered or added to. An item is applied only when that
#     signature verifies under the identity OMEMO holds for the signing
#     device of ours (tackyomemo verify_device_label) and OMEMO would encrypt
#     to that device (this one; or one trusted, or undecided under blind
#     trust while no device of ours is verified: the rule a draft is sealed
#     under, OwnDeviceTrusted), and when it then opens with this device's
#     key. Anything else is refused and logged with a fixed reason, never
#     the text. The node is whitelist, so no contact writes it, but the
#     server does, and it holds every device's public drafts key (it serves
#     the keys node), so it could seal a draft of its own making to our
#     devices; that is why a sealed item without a signature, such as the
#     devices of v0.9.9-alpha3 published, is refused as well (they read
#     what this device writes as before).
#     The pre-sealing plaintext item
#       <draft xmlns='urn:libtacky:drafts:0' ts='RFC3339' usec='N'><body>text</body></draft>
#     is never read any more (ignored, logged once a connection): the
#     server could as well have written it. This device never writes one;
#     one still on the server goes when the chat's draft is next saved here
#     (the sealed item replaces it, same id) or cleared (retracted).
#     A retracted item is no draft. ts is whole seconds (what the first
#     clients read); usec, 0-999999, the microseconds within that second,
#     so two devices editing within one second still agree on which draft is
#     newer. The newer stamp wins on every device; an equal one is ours.
#     An item whose id is not a chat JID is ignored.
#   urn:libtacky:pins:0    one item, id `current`, every chat's pinned
#       messages, the whole list each time, as the mute list:
#       <pins xmlns='urn:libtacky:pins:0'>
#         <chat jid='J'><message id='ID' at='RFC3339'/>...</chat>...
#       </pins>
#     ID is the message's server stanza-id, else its origin-id, else the
#     id we sent it under: what every device of the account can find it
#     by (messagestore resolveTargetTs). `at` is when it was pinned; the
#     list is in pinning order. Pins are this account's own (the user,
#     2026-10-05: "Implement 'pinned messages' at least for myself using
#     existing chatstate sync"): nothing is told to the chat's peer.
#     Last writer wins; a chat not listed has none.
#   urn:libtacky:drafts-keys:0  one item per device, id = its OMEMO device id:
#       <key xmlns='urn:libtacky:drafts-keys:0' device='N'>
#         <pub>B64 X25519 public key</pub><sig>B64 XEdDSA signature</sig>
#       </key>
#     Each device's drafts key: an X25519 pair of its own, made the way the
#     fpush envelope key is (keypair.tcl) but never the same key, and kept
#     in the module store (chatsync/drafts_private_key, drafts_public_key).
#     sig is the device's OMEMO identity key over
#       "urn:libtacky:drafts-keys:0" 0x00 <account bare JID> 0x00
#         <device id, 4 bytes big-endian> <pub>
#     (::taco::drafts::keyMessage), so the server cannot slip a key of its
#     own in: a key is sealed to only when that signature verifies under the
#     identity OMEMO holds for that device of ours (tackyomemo
#     verify_device_label) and OMEMO would encrypt to that device (trusted,
#     or undecided under blind trust while no device of ours is verified).
#
#   Sealing a draft (::taco::drafts::seal): a fresh 32-byte content key and
#   12-byte IV; the body (UTF-8) under AES-256-GCM, the associated data
#   "urn:libtacky:drafts:1" 0x00 <chat> 0x00 <stamp in microseconds>, so
#   neither the chat nor the stamp can be changed; the content key sealed to
#   each recipient's drafts key with tclcrypto box_seal (the fpush envelope:
#   X25519, HKDF-SHA256, AES-256-GCM) under the label
#   "urn:libtacky:drafts:1 key"; and the whole signed by this device's
#   OMEMO identity (tackyomemo sign) as above. This device is always a
#   recipient. A device without an OMEMO identity yet (or a build without
#   OMEMO) keeps its drafts on this device and publishes nothing; that is
#   logged once a connection, never with a draft's text, and no key is ever
#   logged. A device that joins later reads a draft once another device
#   saves it again.
#
# All three nodes are published XEP-0223 style (access_model whitelist,
# persist_items true) so only the account's own devices read them, and all
# three namespaces are in our caps with +notify. All three are read once on
# <Ready>; this device's drafts key is published after the keys node
# answers, or when OMEMO makes its identity (omemo <IdentityReady>).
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

snit::type taco_chatsync {
    option -client -readonly yes

    typevariable NS_MUTE  urn:libtacky:mute:0
    typevariable NS_DRAFT urn:libtacky:drafts:0
    typevariable NS_SEALED urn:libtacky:drafts:1
    typevariable NS_KEYS urn:libtacky:drafts-keys:0
    typevariable NS_PINS urn:libtacky:pins:0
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
    # clear, and must not bring it back (ApplyDraftItem).
    variable Cleared {}
    # 1 while a remote list is being applied: notify <Settings> then must
    # not republish what was just read.
    variable Applying 0
    # 1 once this connection logged that the server keeps nothing private.
    variable NoPepLogged 0
    # 1 once this connection logged that drafts stay here for want of an
    # OMEMO identity.
    variable NoSealLogged 0
    # 1 once this connection logged a plaintext (urn:libtacky:drafts:0)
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
        set raw [$client setting get -key $MUTES_KEY]
        if {$raw ne "" && ![catch {dict size $raw}]} { set Mutes $raw }
        set Pins {}
        set raw [$client setting get -key $PINS_KEY]
        if {$raw ne "" && ![catch {dict size $raw}]} { set Pins $raw }
        foreach key [$client setting list] {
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
        $client pubsub publishPrivate $NS_PINS [j item -id $MUTE_ITEM { j #as-is $node }] \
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
        set remote {}
        if {$itemNode ne ""} {
            xsearch $itemNode pins chat -script chatNode {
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
        $client pubsub publishPrivate $NS_MUTE [j item -id $MUTE_ITEM { j #as-is $node }] \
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
        set remote {}
        if {$itemNode ne ""} {
            xsearch $itemNode chats chat -script chatNode {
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
        dict unset Cleared $jid
        dict set Drafts $jid [dict create ts $ts text $opts(-text)]
        $self SaveDraft $jid
        $client emit chats <Draft> -jid $jid -text $opts(-text) -ts $ts
        $self PublishDraft $jid $ts $opts(-text)
    }

    # Sealed to our own devices, or not published at all: never in clear.
    method PublishDraft {jid ts text} {
        set recipients [$self SealRecipients]
        if {![llength $recipients]} {
            if {!$NoSealLogged} {
                set NoSealLogged 1
                jlog inform "chatsync: drafts stay on this device: no OMEMO identity to seal them with"
            }
            return
        }
        set sealed [::taco::drafts::seal $jid $ts $text $recipients [$self OmemoHandle]]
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
        if {$retract} { dict set Cleared $jid [clock microseconds] }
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
        set drafts [xsearch $itemNode draft -ns $NS_SEALED]
        if {[llength $drafts] == 0} {
            if {[llength [xsearch $itemNode draft -ns $NS_DRAFT]] && !$LegacyLogged} {
                set LegacyLogged 1
                jlog inform "chatsync: a plaintext draft item ($NS_DRAFT, an older client's) was ignored: only sealed and signed drafts are read"
            }
            return
        }
        set draftNode [lindex $drafts 0]
        set stamp [xsearch $draftNode -get @ts]
        set ts 0
        if {$stamp ne "" && ![catch {Rfc3339ToEpoch $stamp} secs]} {
            set ts [expr {$secs * 1000000}]
            set usec [xsearch $draftNode -get @usec]
            if {[regexp {^[0-9]{1,6}$} $usec]} {
                incr ts [scan $usec %d]
            }
        }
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
        if {[catch {$self VerifyDraft $h $jid $ts $draftNode} reason]} {
            # Not signed by a device of ours that OMEMO trusts: whoever can
            # write the node (the server, holding every drafts key) may
            # have sealed it to us. One of VerifyDraft's fixed reasons.
            jlog inform "chatsync: draft for $jid refused: $reason"
            return
        }
        if {[catch {$self OpenDraft $h $jid $ts $draftNode} text]} {
            # Not sealed to this device (it joined later, or its key was
            # not trusted yet), or altered: the draft stays as it is. The
            # error is one of OpenDraft's fixed reasons, never the text.
            jlog debug "chatsync: draft for $jid not readable here: $text"
            return
        }
        dict unset Cleared $jid
        if {$text eq ""} {
            $self ClearDraft $jid 0
            return
        }
        dict set Drafts $jid [dict create ts $ts text $text]
        $self SaveDraft $jid
        $client emit chats <Draft> -jid $jid -text $text -ts $ts
    }

    # -- the envelope, for other private nodes ---------------------------

    # What another module publishes under the same seal as a draft
    # (tagsync.tcl): $text sealed to this device and every own device a
    # draft would be sealed to, and signed by this device's OMEMO identity,
    # with $context (the publishing node's namespace, no chat JID) in the
    # chat's place of the associated data and the signature, so a sealed
    # draft can never be read as a tags list or the other way round; "" when
    # there is no OMEMO identity to seal with (logged once a connection, by
    # the caller's name).
    method sealFor {what context ts text} {
        set recipients [$self SealRecipients]
        if {![llength $recipients]} {
            if {!$NoSealLogged} {
                set NoSealLogged 1
                jlog inform "chatsync: $what stay on this device: no OMEMO identity to seal them with"
            }
            return ""
        }
        return [::taco::drafts::seal $context $ts $text $recipients [$self OmemoHandle]]
    }

    # The text of an envelope sealFor made (here or on another own device):
    # verified first (VerifyDraft: signed by a device of ours OMEMO would
    # encrypt to), then opened with this device's key. An error with one of
    # their fixed reasons otherwise, never the text.
    method openSealed {context ts node} {
        set h [$self OmemoHandle]
        if {$h eq ""} { error "no OMEMO identity" }
        $self VerifyDraft $h $context $ts $node
        return [$self OpenDraft $h $context $ts $node]
    }

    # -- drafts: the keys they are sealed to ------------------------------

    # The tackyomemo handle, "" while there is no identity (or no OMEMO).
    method OmemoHandle {} {
        if {[catch {$client omemo handle} h]} { return "" }
        return $h
    }

    # {priv pub}: this device's drafts key, made on first use.
    method DraftKeypair {} {
        if {$KeyPair eq ""} {
            set KeyPair [::taco::keypair::ensure $client chatsync \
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
        set acc [tacky::omemo::jid $h]
        set own [tacky::omemo::device_id $h]
        set out [list [list $own [lindex [$self DraftKeypair] 1]]]
        dict for {dev entry} $DraftKeys {
            if {$dev == $own} continue
            set msg [::taco::drafts::keyMessage $acc $dev [dict get $entry pub]]
            if {[catch {tacky::omemo::verify_device_label $h $acc $dev \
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
        switch -- [tacky::omemo::trust $h $acc $dev] {
            trusted { return 1 }
            undecided { return [expr {[tacky::omemo::blind_trust $h] && ![OwnVerified $h $acc]}] }
        }
        return 0
    }

    proc OwnVerified {h acc} {
        foreach row [tacky::omemo::peer_devices $h $acc] {
            if {[dict get $row trust] eq "trusted"} { return 1 }
        }
        return 0
    }

    # The device of ours that signed a sealed draft, once its signature
    # verifies under the identity OMEMO holds for that device and OMEMO
    # would encrypt to it (this device, or OwnDeviceTrusted); an error
    # naming one fixed reason otherwise, never the text.
    method VerifyDraft {h jid ts draftNode} {
        set acc [tacky::omemo::jid $h]
        lassign [::taco::drafts::signature $acc $jid $ts $draftNode] dev msg sig
        if {[catch {tacky::omemo::verify_device_label $h $acc $dev $msg $sig} verdict]
                || $verdict ne "ok"} {
            error "the signature does not verify under a device of ours"
        }
        if {$dev != [tacky::omemo::device_id $h] && ![OwnDeviceTrusted $h $acc $dev]} {
            error "signed by a device of ours that is not trusted"
        }
        return $dev
    }

    # The text of a sealed draft, opened with this device's key; an error
    # when there is no key for this device or the item does not open.
    method OpenDraft {h jid ts draftNode} {
        ::taco::drafts::open $jid $ts $draftNode [tacky::omemo::device_id $h] \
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
        if {$keyNode eq "" || ![::taco::drafts::isDeviceId $id]
                || [xsearch $keyNode -get @device] ne $id} return
        if {[catch {
            set pub [binary decode base64 -strict [xsearch $keyNode pub -get body]]
            set sig [binary decode base64 -strict [xsearch $keyNode sig -get body]]
        }] || [string length $pub] != 32 || [string length $sig] != 64} return
        dict set DraftKeys $id [dict create pub $pub sig $sig]
    }

    # Publishes this device's drafts key, signed by its OMEMO identity,
    # unless the node already holds exactly that.
    method PublishOwnKey {args} {
        set h [$self OmemoHandle]
        if {$h eq ""} return
        if {[catch {$client pubsub pep} pep] || $pep eq "unsupported"} return
        set acc [tacky::omemo::jid $h]
        set dev [tacky::omemo::device_id $h]
        set pub [lindex [$self DraftKeypair] 1]
        if {[dict exists $DraftKeys $dev]} {
            set have [dict get $DraftKeys $dev]
            if {[dict get $have pub] eq $pub && [tacky::omemo::verify_device_label $h $acc $dev \
                    [::taco::drafts::keyMessage $acc $dev $pub] [dict get $have sig]] eq "ok"} return
        }
        set sig [tacky::omemo::sign $h [::taco::drafts::keyMessage $acc $dev $pub]]
        dict set DraftKeys $dev [dict create pub $pub sig $sig]
        $client pubsub publishPrivate $NS_KEYS [j item -id $dev {
            j key -ns $NS_KEYS -device $dev {
                j pub -body [binary encode base64 $pub]
                j sig -body [binary encode base64 $sig]
            }
        }] [PrivateOptions max] [mymethod OnPublishResult "drafts key"]
    }

    # A chat's JID as the chat list keys it: a contact or a room PM (a JID),
    # or a room (its JID with ?join). Never a urn: (a domain may hold ':'),
    # the context other nodes seal under in a chat's place (sealFor).
    proc IsChatJid {id} {
        regsub {\?join$} $id {} bare
        expr {$bare ne "" && ![string match -nocase urn:* $bare] && [jid valid $bare]}
    }

    proc AsBool {value} {
        return [expr {$value in {1 true yes on}}]
    }
}

# The drafts' cipher, apart from the module so a test can play another
# device of the account with it.
namespace eval ::taco::drafts {
    variable NS_SEALED urn:libtacky:drafts:1
    variable NS_KEYS urn:libtacky:drafts-keys:0
    variable LABEL "urn:libtacky:drafts:1 key"
}

# What a device's OMEMO identity signs to vouch for its drafts key.
proc ::taco::drafts::keyMessage {acc dev pub} {
    variable NS_KEYS
    return [binary format a*ca*cIa* $NS_KEYS 0 [encoding convertto utf-8 $acc] 0 $dev $pub]
}

proc ::taco::drafts::aad {chat ts} {
    variable NS_SEALED
    return [binary format a*ca*ca* $NS_SEALED 0 [encoding convertto utf-8 $chat] 0 $ts]
}

# What the publishing device's OMEMO identity signs over a sealed draft:
# the account, the device, the chat and the stamp, then every byte the
# item carries (the IV, the ciphertext, each recipient's id and sealed key
# in order), each variable part with its length in front so no two inputs
# read the same. $keys: {rid wrapped} per <key/>, raw bytes.
proc ::taco::drafts::sigMessage {acc dev chat ts iv ct keys} {
    variable NS_SEALED
    set parts [list \
        [binary format a*ca*cIa*ca*c $NS_SEALED 0 [encoding convertto utf-8 $acc] 0 $dev \
            [encoding convertto utf-8 $chat] 0 $ts 0] \
        [binary format Ia*Ia*I [string length $iv] $iv [string length $ct] $ct [llength $keys]]]
    foreach k $keys {
        lassign $k rid wrapped
        lappend parts [binary format IIa* $rid [string length $wrapped] $wrapped]
    }
    return [binary format [string repeat a* [llength $parts]] {*}$parts]
}

# A device id as the keys and sig elements carry it.
proc ::taco::drafts::isDeviceId {id} {
    expr {[regexp {^[1-9][0-9]{0,9}$} $id] && $id <= 0x7fffffff}
}

# The <draft xmlns='urn:libtacky:drafts:1'/> for $text in $chat, stamped
# $ts (microseconds), sealed to each {device pub} of $recipients and signed
# by the OMEMO identity behind the tackyomemo handle $h (the publishing
# device's).
proc ::taco::drafts::seal {chat ts text recipients h} {
    variable NS_SEALED
    variable LABEL
    set key [tclcrypto::random 32]
    set iv [tclcrypto::random 12]
    set ct [tclcrypto::aead_seal $key $iv [aad $chat $ts] [encoding convertto utf-8 $text]]
    set wrapped {}
    foreach r $recipients {
        lassign $r dev pub
        lappend wrapped [list $dev [tclcrypto::box_seal $LABEL $pub $key]]
    }
    set acc [tacky::omemo::jid $h]
    set dev [tacky::omemo::device_id $h]
    set sig [tacky::omemo::sign $h [sigMessage $acc $dev $chat $ts $iv $ct $wrapped]]
    return [j draft -ns $NS_SEALED -ts [clock format [expr {$ts / 1000000}] \
            -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1] -usec [expr {$ts % 1000000}] {
        j payload -iv [binary encode base64 $iv] -body [binary encode base64 $ct]
        foreach k $wrapped {
            lassign $k rid w
            j key -rid $rid -body [binary encode base64 $w]
        }
        j sig -by $dev -body [binary encode base64 $sig]
    }]
}

# {dev message sig}: the device a sealed <draft/> for $chat at $ts says
# signed it, what that signature must be over (sigMessage, rebuilt from
# the item as it arrived) and the signature's 64 bytes; an error, one of
# two fixed reasons, when the item carries no signature or a malformed one.
# Whether the signature holds is for the caller, with the identity it has.
proc ::taco::drafts::signature {acc chat ts draftNode} {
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
    return [list $dev [sigMessage $acc $dev $chat $ts $iv $ct $keys] $sig]
}

# The text of a sealed <draft/> for device $dev holding the drafts private
# key $priv; an error when no key is for $dev or anything fails to open.
proc ::taco::drafts::open {chat ts draftNode dev priv} {
    variable LABEL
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
    if {[catch {tclcrypto::box_open $LABEL $priv $wrapped} key]} { error "the key does not open" }
    if {[catch {tclcrypto::aead_open $key $iv [aad $chat $ts] $ct} plain]} {
        error "the draft does not open"
    }
    if {[catch {encoding convertfrom -profile strict utf-8 $plain} text]} {
        error "the draft is not UTF-8"
    }
    return $text
}
