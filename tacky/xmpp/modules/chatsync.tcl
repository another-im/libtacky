# tacky_chatsync - what a chat's other devices should know: the mute policy,
# the pinned messages and the draft, synced through private PEP nodes
# (docs/protocol/mute-0.md, pins-0.md, drafts-0.md), each item sealed under
# our PTE mechanism
# https://ns.another.im/sealed/1 (pte_seal.tcl, whose header says how an item is sealed,
# signed and read, and why).
#
# None has a XEP, so the namespaces are ours and said so (ROBOTS.md rule 8).
#
# A device without an OMEMO identity (or a build without OMEMO) cannot seal:
# its drafts stay on it and nothing of them is published; its mute list and
# pins are published in clear, the element itself as the item's payload, as
# before PTE, so it does not lose their sync. Each is logged once a
# connection, never with the content. A device that joins later reads all
# three once a device of ours that can seals them again to it (pte_seal.tcl,
# sealing again); until then it publishes no mute list or pins over the
# account's (a list newer than theirs, which the others would take its few
# entries as the whole of): a chat muted or pinned there meanwhile
# is held, and goes up over the account's list once that list is read here,
# its other chats kept. Since an event can be missed, a read that found one
# of the three sealed to other devices only reads that node again after
# pte_seal's REFETCH_MS (Refetch).
#
# The drafts are sealed again for a new own device (trusted, or taken by
# blind trust; one untrusted gets nothing) only as the chat's current draft
# here (ResealDraft, pte_seal's resealable hook): a draft cleared here is
# never brought back for it, a newer one here goes up in the node's item's
# place under its own stamp, and once the copy is up a change that crossed
# it (another device's newer draft, a clear here or elsewhere) is put right:
# the newer draft up again, or the item retracted again. pte_seal makes it
# once per new device (reseal_covered) and one pass for devices that come
# together.
#
# Read, never written: a mute list or pins in clear (a device without OMEMO;
# while no sealed one has been read or written here), and the sealed <draft
# xmlns='https://ns.another.im/drafts/1'/> drafts (pte_seal.tcl) -- a reader that in
# practice finds nothing: no tagged release wrote that name, and the drafts
# of v0.9.9-alpha3 to v1.0.0-alpha4, written under older prefixes that are
# in their associated data and signature, do not open under it
# (docs/protocol/drafts-1.md). A device older than v1.0.0-alpha5 reads none
# of the PTE items: it keeps its own drafts, and it takes a mute list or
# pins it cannot read as an empty one, so it shows every chat with the
# default policy and no pins until it upgrades (or the next change from a
# device without OMEMO).
#
# The nodes:
#
#   https://ns.another.im/mute/0    one item, id `current`, the whole list each time:
#       <chats xmlns='https://ns.another.im/mute/0'>
#         <chat jid='J' muted='0|1' mentions='0|1' ?quiet='1'? until='never|RFC3339'
#               back='all|quiet|mentions|none'/>...
#       </chats>
#     quiet (since 1.3.0) on every chat not muted, 1 for a quiet one (notify
#     Quiet), 0 otherwise; a list without it is an older device's, and a
#     chat it did not change keeps the quiet this device has.
#     back (since 1.0.5, all|mentions|none; quiet since 1.3.0) only on a
#     room's mute with an end: the level the room goes back to when it lapses (notify Back);
#     without it, as an older device writes and reads it, the room's
#     default -- save that an entry the same as ours but for a missing
#     back (an older device republishing the list) keeps ours.
#     sealed under PTE (the item's stamp: when it was published, past the
#     stamp here). A chat that is not listed has the default policy (a room
#     starts muted with mentions on, a 1:1 chat unmuted -- messagestore
#     notifyPolicy). Last writer wins; the list is small. A sealed
#     list is applied only when its stamp is newer than the one
#     kept here (setting chatsync_mutes_ts: the last list sealed here or
#     applied), so the server cannot replay an older one of ours; what
#     carries no stamp -- a list in clear (a device without OMEMO, or
#     before v1.0.0-alpha5), an item with neither a PTE element nor a
#     <chats/>, a purge -- is applied only while no stamp is kept here, and
#     empties the list for the latter two. A PTE element refused or not
#     readable here changes nothing.
#   https://ns.another.im/drafts/0  the drafts node: one item per chat, id = the chat
#     JID, sealed under PTE, the plaintext
#       <draft xmlns='https://ns.another.im/drafts/0' ts='RFC3339' usec='N'><body>text</body></draft>
#     (the element the first clients published in clear) with the same
#     stamp as the <sealed/>; the <sealed/>'s is the one read.
#     The plaintext item itself (<draft xmlns='https://ns.another.im/drafts/0'/> as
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
#   https://ns.another.im/pins/0    one item, id `current`, every chat's pinned
#       messages, the whole list each time, as the mute list (sealed under
#       PTE, in clear without an OMEMO identity):
#       <pins xmlns='https://ns.another.im/pins/0'>
#         <chat jid='J'><message id='ID' at='RFC3339'><also id='ID2'/>...</message>...</chat>...
#       </pins>
#     ID is the message's server stanza-id, else its origin-id, else the
#     id we sent it under: what every device of the account can find it
#     by (messagestore resolveTargetTs); since 1.3.0 the message's other
#     ids ride as <also/> (optional, at most four, none in a room), for a
#     device that holds it under one of those alone. A pin whose message is
#     not stored here is kept, told again when the message is stored, and
#     asked of the chat's archive by its id once a sync settles
#     (FetchUnresolved, FetchAround). `at` is when it was pinned; the
#     list is in pinning order. Pins are this account's own: nothing
#     is told to the chat's peer.
#     Last writer wins, under the mute list's stamp rule (setting
#     chatsync_pins_ts); a chat not listed has none.
#
#   https://ns.another.im/chatstyle/0  (since 1.3.0; docs/protocol/chatstyle-0.md) one
#     item, id `current`, every chat's style the user chose (wallpaper,
#     accent, dim, blur, a picture), the whole list each time, kept in step
#     by pte_seal's synced lists (`pte_seal sync chatstyle`, the pinned
#     chats' way): always sealed, read only when signed by this device or
#     one of ours the user verified, a newer list replacing the one here
#     whole. A device without an OMEMO identity neither reads nor writes
#     it.
#       <styles xmlns='https://ns.another.im/chatstyle/0'>
#         <chat jid='J' wallpaper='pattern|plain|image|none' accent='#rrggbb|auto'
#               dim='0..1' blur='0..1'>
#           <image url='aesgcm://...' type='image/jpeg' size='N' width='W'
#                  height='H' hash='sha-256:BASE64'/>
#         </chat>...
#         <chat jid='J' look='theirs|default|own'/>  (a chat only)
#         <chat wallpaper='pattern' color='#c9a0dc' label='Work'/>
#                                          (no jid: the account's default;
#                                          color, label only there)
#       </styles>
#     A list of 1.3.0-rc7 dev builds may still carry publish='1' on the
#     default: read once as the flag below while its own item is absent,
#     never written again.
#     The picture's bytes are never in the item: encrypted as an OMEMO
#     media share is (a fresh AES-256-GCM key) and put on the account's
#     personal storage (file upload -personal 1, storage-0.md), the key
#     only in the item's aesgcm:// url. Each device fetches it once into
#     the file store, checks it against `hash`, and only from a host of
#     the storage service's domain, the upload service's or the account's
#     (storage-0.md §6, file KeepHostOk).
#
#   https://ns.another.im/style-publish/0  (since 1.3.0; docs/protocol/style-publish-0.md)
#     one item, id `current`: whether the host publishes the account's
#     accent and background to contacts (`set_style -publish`), a synced
#     list of pte_seal's of its own, with its own stamp, so only an
#     explicit flip moves it (an edit of the chat styles never does):
#       <publish xmlns='https://ns.another.im/style-publish/0' on='0|1'/>
#     Kept in the settings chatsync_style_publish (0|1, unset before the
#     first choice) and chatsync_style_publish_ts.
#
# All three nodes are published XEP-0223 style (access_model whitelist,
# persist_items true) so only the account's own devices read them, all three
# namespaces are in our caps with +notify, and all three are read once on
# <Ready>.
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
#   tacky chatsync Mute    -acc A -jid J ?-until never|<seconds>|<RFC3339>?
#   tacky chatsync Unmute  -acc A -jid J
#   tacky chatsync Draft   -acc A -jid J -text T     ("" retracts)
#   tacky chatsync Drafts  -acc A                    -> {jid {text T ts TS}}
#   tacky chatsync PinMessage   -acc A -jid J -id ID
#   tacky chatsync UnpinMessage -acc A -jid J -id ID
#   tacky chatsync PinnedMessages -acc A -jid J
#       -> [{id ID at SECS timestamp TS}...] in pinning order, TS 0 for a
#          message not stored here (yet)
#   tacky chatsync SetStyle -acc A ?-jid J? ?-wallpaper W? ?-accent C?
#       ?-dim D? ?-blur B? ?-image PATH?   (no -jid: the account's default)
#       ?-color C? ?-label L? ?-publish 0|1?  (the default only: the
#       account's accent and its name among our accounts, and whether the
#       host publishes the accent and background, a flag synced as its own
#       item (style-publish/0); never published here)
#       ?-look theirs|default|own|""?  (a chat only: which look it takes)
#   tacky chatsync ClearStyle -acc A ?-jid J?
#   tacky chatsync Style -acc A ?-jid J?   -> the chat's style, {} for none
#   tacky chatsync Styles -acc A           -> [{jid J ...}...]
#
# Events:
#   chats <Draft> -jid J -text T -ts TS   (T "" and TS 0 when the draft went)
#   chats <PinnedMessages> -jid J -pins L  (L as pinned_messages answers)
#   chats <ChatStyles> -styles L  (L as styles answers; a newer list from
#       another device applied, or a picture fetched)
#   (mute changes arrive as notify <Settings>, notify.tcl)

tacky::type tacky_chatsync {
    option -client -readonly yes


    typevariable NS_MUTE  https://ns.another.im/mute/0
    typevariable NS_DRAFT https://ns.another.im/drafts/0
    typevariable NS_SEALED https://ns.another.im/drafts/1
    typevariable NS_PINS https://ns.another.im/pins/0
    typevariable PINS_KEY chatsync_pins
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable MUTE_ITEM current
    typevariable MUTES_KEY chatsync_mutes
    # node -> the account setting its list's stamp is kept under.
    typevariable STAMP_KEYS {https://ns.another.im/mute/0 chatsync_mutes_ts https://ns.another.im/pins/0 chatsync_pins_ts}

    variable client
    # chat_jid -> {muted M mentions N until U}, U "" | never | epoch seconds
    variable Mutes {}
    # chat_jid -> {text T ts TS} (TS: microseconds)
    variable Drafts {}
    # chat_jid -> [{id ID at SECS ?also {ID...}?}...], in pinning order
    # (NS_PINS); `also` the message's other ids where the pinning device
    # knew more than one (PinIds).
    variable Pins {}
    # chat_jid\nid -> 1: the pins asked of the chat's archive by id this
    # session (FetchUnresolved), at most MaxFetch.
    variable Fetched -array {}
    # chat_jid -> 1: the chats with an unresolved pin to ask the archive
    # for once the chat's sync settles (message:<Settled>).
    variable HeldFetch {}
    typevariable MaxFetch 64
    # The most `also` ids a pin keeps: a row has three ids.
    typevariable MaxAlso 4
    # node (mute, pins) -> the stamp of the list here (microseconds): the
    # last one sealed here or applied from the node; 0 for none yet. A list
    # on the node is applied only when newer (StatePayloadIn).
    variable Stamps {}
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
    # 1 once this connection logged that the mute list and the pins went
    # out in clear for want of an OMEMO identity.
    variable PlainLogged 0
    # 1 once this connection logged a plaintext (https://ns.another.im/drafts/0)
    # item ignored.
    variable LegacyLogged 0
    # node (mute, pins) -> what this connection knows of the list on the
    # server: pending (not read yet), unreadable (an item there is not
    # sealed to this device), known (read, absent, or one we may replace).
    # Nothing is published over a list not known: a device that joined
    # later would replace the account's whole list with its own few
    # entries, which the others take as the truth. A node not in the dict
    # (no <Ready> yet) is published to.
    variable NodeState {}
    # The chats whose mute policy or pins changed here while their node's
    # list was not known: put back over that list once it is, and published.
    variable HeldMutes {}
    variable HeldPins {}
    # node -> the device of ours that signed the item there that is not
    # readable here (UnreadableSigner): what is held goes up over the item
    # once that device is no longer one of ours.
    variable UnreadSigner {}
    # 1 when a draft on the server was not readable here this connection.
    variable DraftsUnread 0
    # What the last read or event could not open, kept to be opened again
    # when our own devices change (Reread) in place of a second fetch of the
    # same bytes: node (mute, pins) -> its item, and chat -> its draft item.
    # A newer item comes as the node's event.
    variable KeptItems {}
    variable KeptDrafts {}
    # The pending re-read of what was not readable (after idle); "" for none.
    variable RereadToken ""
    # chat_jid -> {item NODE} or {retract}: the drafts a burst of inbound
    # stanzas brought, the last of each chat alone, applied as the burst
    # settles (OnSettling). A suspended session's replay brings our other
    # devices' every edit of a draft, each a notification of the node, and
    # each would be opened, stored and told in turn though every one but
    # the last is gone at once.
    variable DraftQueue {}
    # A read that found an item sealed to other devices of ours only (this
    # one joined later) reads its node again after pte_seal's REFETCH_MS,
    # once each a connection, in case the copy another device seals again
    # for this one comes with no event (Refetch); the timer and the tries.
    variable RefetchToken ""
    variable Refetches 0
    # chat -> the stamp of the draft pte_seal just sealed again, waiting
    # for the burst that may hold the chat's newer draft or retraction to
    # settle (ResealDraft sealed).
    variable Resealed {}

    # -- chat styles (https://ns.another.im/chatstyle/0) --
    typevariable NS_STYLE https://ns.another.im/chatstyle/0
    typevariable STYLES_KEY chatsync_styles
    typevariable STYLES_TS_KEY chatsync_styles_ts
    # The bounds (chatstyle-0.md §6): chats with a style, an attribute's
    # bytes, a picture's bytes, and the plaintext item's bytes, which
    # sealed (base64, one key per device) must still fit ejabberd's
    # default stanza limit of 256 KiB.
    typevariable MAX_STYLES 500
    # An account's label among the user's accounts (set_style -label), in characters.
    typevariable MAX_LABEL 64
    typevariable MAX_ATTR 64
    typevariable MAX_IMAGE 4194304
    typevariable MAX_ITEM 131072
    typevariable IMAGE_TYPES {image/jpeg jpg image/png png image/webp webp}
    # chat jid ("" the account default) -> {wallpaper W accent A dim D blur
    # B image {url type size width height hash}}, each key only when set.
    variable Styles {}

    # -- the publish flag (https://ns.another.im/style-publish/0) --
    typevariable NS_PUBLISH https://ns.another.im/style-publish/0
    typevariable PUBLISH_KEY chatsync_style_publish
    typevariable PUBLISH_TS_KEY chatsync_style_publish_ts
    # The stamp a flag taken over from a chat styles list gets (Load,
    # ApplyStylesItem): older than any explicit flip, which wins over it.
    typevariable PUBLISH_MOVED_TS 1
    # 1 when the host publishes the account's appearance, else 0.
    variable Publish 0
    # chat jid -> the number of the picture upload under way for it: an
    # upload whose number is no longer here (a later set_style, a clear)
    # puts nothing on the style when it ends.
    variable ImageJobs {}
    variable ImageSerial 0
    # url -> 1 while its picture is being fetched; url -> refused when its
    # host is none of ours (logged once, not fetched, left out of the view).
    variable Fetching {}
    variable Refused {}
    # The pending look for pictures not fetched yet (after idle).
    variable FetchToken ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS_MUTE -own-only [mymethod OnMuteEvent]
        $client pubsub handler $NS_DRAFT -own-only [mymethod OnDraftEvent]
        $client pubsub handler $NS_PINS -own-only [mymethod OnPinsEvent]
        $client caps addFeature $NS_PINS+notify
        $client caps addFeature $NS_MUTE+notify
        $client caps addFeature $NS_DRAFT+notify
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self notify:<Settings> [mymethod OnSettings]
        $client bus subscribe $self omemo:<TrustList> [mymethod OnTrustList]
        $client bus subscribe $self omemo:<SelfReady> [mymethod OnSelfReady]
        $client bus subscribe $self <Settling> [mymethod OnSettling]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
        # A pin's message stored after the pin (live, a catch-up's or a
        # history page, the archive asked by id) tells the chat's pins
        # again; one still missing once a sync settles is asked for.
        $client bus subscribe $self messagestore:<Inserted> [mymethod OnInserted]
        $client bus subscribe $self message:<Settled> [mymethod OnSettled]
        # pte_seal seals their items again for an own device that joins.
        $client pte_seal resealable $NS_MUTE 1
        $client pte_seal resealable $NS_PINS 1
        $client pte_seal resealable $NS_DRAFT max usable usable [mymethod ResealDraft]
        # The chat styles: a synced list of pte_seal's (always sealed, read
        # under -signer verified, as the pinned chats are).
        $client pte_seal sync chatstyle -node $NS_STYLE -what "chat styles" \
            -list "a chat styles list" -signer verified -stamp [mymethod stylesTs] \
            -snapshot [mymethod StylesItem] -apply [mymethod ApplyStylesItem]
        # The publish flag: its own list, so the newest explicit flip wins
        # whatever the chat styles list did meanwhile.
        $client pte_seal sync style-publish -node $NS_PUBLISH -what "appearance publish flags" \
            -list "an appearance publish flag" -signer verified -stamp [mymethod publishTs] \
            -snapshot [mymethod PublishItem] -apply [mymethod ApplyPublishItem]
        $self Load
    }

    destructor {
        tacky::clock after cancel $RereadToken
        tacky::clock after cancel $RefetchToken
        tacky::clock after cancel $FetchToken
        catch {$client pubsub unhandler $NS_MUTE}
        catch {$client pubsub unhandler $NS_DRAFT}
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
        set Styles {}
        set raw [$client setting get -key $STYLES_KEY]
        if {$raw ne "" && ![catch {dict size $raw}]} { set Styles $raw }
        $self LoadPublish
        set Stamps {}
        dict for {node key} $STAMP_KEYS {
            set raw [$client setting get -key $key]
            dict set Stamps $node [expr {[string is entier -strict $raw] && $raw > 0 ? $raw : 0}]
        }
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
                $client notify SetBack $jid [dict getdef $pol back ""]
                $client notify set -chat $jid -muted [dict get $pol muted] \
                    -mentions [dict get $pol mentions] -quiet [dict getdef $pol quiet 0] \
                    -until [dict get $pol until]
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

    # -- ready: read the nodes --------------------------------------------

    method OnReady {args} {
        set NoPepLogged 0
        set PlainLogged 0
        set LegacyLogged 0
        dict set NodeState $NS_MUTE pending
        dict set NodeState $NS_PINS pending
        tacky::clock after cancel $RereadToken
        set RereadToken ""
        tacky::clock after cancel $RefetchToken
        set RefetchToken ""
        set Refetches 0
        set KeptItems {}
        set KeptDrafts {}
        # An anonymous account has no chat state of its own in PEP (since
        # 1.3.0-rc1).
        if {![catch {$client anonymous} anon] && $anon} return
        $self Read $NS_MUTE OnMuteResult
        $self Read $NS_DRAFT OnDraftResult
        $self Read $NS_PINS OnPinsResult
        # A picture a style names that is not in the file store yet (the
        # last session ended before it came, or failed).
        tacky::clock after cancel $FetchToken
        set FetchToken [tacky::clock after idle [mymethod FetchMissing]]
    }

    method OnDown {args} {
        tacky::clock after cancel $RefetchToken
        set RefetchToken ""
    }

    # The nodes fetched again a while after a read found an item sealed to
    # other devices of ours only; nothing once a read opened it.
    method ScheduleRefetch {} {
        if {$RefetchToken ne ""} return
        set delays $::xmpp::client::pte_seal::REFETCH_MS
        if {$Refetches >= [llength $delays]} return
        set RefetchToken [tacky::clock after [lindex $delays $Refetches] [mymethod Refetch]]
        incr Refetches
    }

    method Refetch {} {
        set RefetchToken ""
        if {[dict getdef $NodeState $NS_MUTE ""] eq "unreadable"} { $self Read $NS_MUTE OnMuteResult }
        if {[dict getdef $NodeState $NS_PINS ""] eq "unreadable"} { $self Read $NS_PINS OnPinsResult }
        if {$DraftsUnread} {
            set KeptDrafts {}
            $self Read $NS_DRAFT OnDraftResult
        }
    }

    method Read {node handler} {
        if {$node eq $NS_DRAFT} { set DraftsUnread 0 }
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $node
        }] -command [mymethod $handler]
    }

    # Our own devices changed (a key in, a device's trust): what was not
    # readable here may be now (another device sealed it to this one, or
    # its signer's key came in), so it is read again, once per turn.
    method OnTrustList {args} {
        if {$RereadToken ne "" || ![dict exists $args -jid]} return
        if {[jid norm [dict get $args -jid]] ne [$client bare]} return
        set RereadToken [tacky::clock after idle [mymethod Reread]]
    }

    # Our own device list was applied (a device of ours left it, or came):
    # what an own device no longer listed sealed and this device could not
    # read is read again, and taken as the server's no more (UnreadableSigner).
    method OnSelfReady {args} {
        if {$RereadToken ne ""} return
        set RereadToken [tacky::clock after idle [mymethod Reread]]
    }

    # What was not readable is opened again from the item kept (KeptItems,
    # KeptDrafts), never fetched again; a node not readable with nothing
    # kept (none such today) is read.
    method Reread {} {
        set RereadToken ""
        foreach {node apply state result} [list $NS_MUTE ApplyMuteItem MutesState OnMuteResult \
                $NS_PINS ApplyPinsItem PinsState OnPinsResult] {
            if {[dict getdef $NodeState $node ""] ne "unreadable"} continue
            if {![dict exists $KeptItems $node]} {
                $self Read $node $result
                continue
            }
            set item [dict get $KeptItems $node]
            dict unset KeptItems $node
            $self $state {*}[$self $apply $item]
        }
        if {$DraftsUnread} {
            set DraftsUnread 0
            set kept $KeptDrafts
            set KeptDrafts {}
            dict for {jid item} $kept { $self ApplyDraftItem $item }
        }
    }

    # -- pinned messages -------------------------------------------------

    # The ids a message of the chat is pinned by: what every device of the
    # account can find it by, the server's stanza-id first, then its
    # origin-id and the id we sent it under. Another device may hold the
    # message under some of them only (a 1:1 message sent there has no
    # stanza-id there, the carbon here does), so a pin carries them all
    # (the first as `id`, the others as `also`). In a room a message is
    # named by the room's stanza-id alone, else (our own send the room has
    # not given one yet) by our own id: an origin-id is the occupant's to
    # choose, so one beside it would let an occupant's message stand for
    # the pinned one on a device that lacks it.
    method RowIds {jid ts} {
        set row [$client message messagestore rowAt $jid $ts]
        if {$row eq ""} {
            return -code error -errorcode {CHATSYNC NO_MESSAGE} "no message at $ts in $jid"
        }
        if {[IsRoomKey $jid]} {
            foreach k {server_id own_id} {
                set id [dict get $row $k]
                if {$id ne ""} { return [list $id] }
            }
            return {}
        }
        set ids {}
        foreach k {server_id origin_id own_id} {
            set id [dict get $row $k]
            if {$id ne "" && $id ni $ids} { lappend ids $id }
        }
        return $ids
    }

    # Every id pin $p of chat $jid names its message by: in a room its
    # `id` alone (RowIds).
    proc PinIds {jid p} {
        if {[IsRoomKey $jid]} { return [list [dict get $p id]] }
        list [dict get $p id] {*}[dict getdef $p also {}]
    }

    # The stamp of the message pin $p names here, by any of its ids, or "".
    # In a room by the room's stanza-id, or our own id on a send of ours
    # (messagestore refTargetTs, ownTargetTs), never by an occupant's
    # origin-id.
    method PinTs {jid p} {
        foreach id [PinIds $jid $p] {
            if {[IsRoomKey $jid]} {
                set ts [$client message messagestore refTargetTs $jid $id]
                if {$ts eq ""} { set ts [$client message messagestore ownTargetTs $jid $id] }
            } else {
                set ts [$client message messagestore resolveTargetTs $jid $id]
            }
            if {$ts ne ""} { return $ts }
        }
        return ""
    }

    tackymethod PinMessage {args} {
        set args [$client message RowArgs $args 1 -id -timestamp -jid]
        set jid [dict get $args -jid]
        set ts [dict get $args -timestamp]
        set ids [$self RowIds $jid $ts]
        if {![llength $ids]} {
            return -code error -errorcode {CHATSYNC NO_ID} "the message at $ts in $jid has no id to pin it by"
        }
        set list [dict getdef $Pins $jid {}]
        foreach p $list {
            foreach id [PinIds $jid $p] {
                if {$id in $ids} { return [$self PinnedMessages -jid $jid] }
            }
        }
        set p [dict create id [lindex $ids 0] at [tacky::clock seconds]]
        if {[llength $ids] > 1} { dict set p also [lrange $ids 1 $MaxAlso] }
        lappend list $p
        dict set Pins $jid $list
        $self PinsChanged [list $jid] 1
        return [$self PinnedMessages -jid $jid]
    }

    tackymethod UnpinMessage {args} {
        set args [$client message RowArgs $args 1 -id -timestamp -jid]
        set jid [dict get $args -jid]
        set ts [dict get $args -timestamp]
        # Every id the message goes by: a pin from another device may name
        # it by one this device would not have chosen.
        set ids {}
        catch {set ids [$self RowIds $jid $ts]}
        set before [dict getdef $Pins $jid {}]
        set after [lmap p $before {
            set hit 0
            foreach id [PinIds $jid $p] { if {$id in $ids} { set hit 1; break } }
            if {$hit || [$self PinTs $jid $p] eq $ts} continue
            set p
        }]
        if {[llength $after] != [llength $before]} {
            if {[llength $after]} { dict set Pins $jid $after } else { dict unset Pins $jid }
            $self PinsChanged [list $jid] 1
        }
        return [$self PinnedMessages -jid $jid]
    }

    tackymethod PinnedMessages {args} {
        set jid [dict get $args -jid]
        set out {}
        foreach p [dict getdef $Pins $jid {}] {
            set ts [$self PinTs $jid $p]
            lappend out [dict create id [dict get $p id] at [dict get $p at] \
                timestamp [expr {$ts eq "" ? 0 : $ts}] \
                message_id [expr {$ts eq "" ? "" : [$client message messagestore idAt $jid $ts]}]]
        }
        return $out
    }

    # Rows stored in a chat with pins: when one carries an id a pin names,
    # the chat's pins are told again (their stamps were 0 for it). A pin
    # from another device names a message this one may not have yet.
    method OnInserted {args} {
        set jid [dict get $args -jid]
        if {![dict exists $Pins $jid]} return
        set want {}
        foreach p [dict get $Pins $jid] { lappend want {*}[PinIds $jid $p] }
        foreach ts [dict get $args -timestamps] {
            set row [$client message messagestore rowFacts $jid $ts]
            if {$row eq "" || [dict get $row kind] ne "message"} continue
            foreach k {server_id origin_id own_id wire_id} {
                set id [dict get $row $k]
                if {$id ne "" && $id in $want} {
                    $client emit chats <PinnedMessages> -jid $jid -pins [$self PinnedMessages -jid $jid]
                    return
                }
            }
        }
    }

    # The pins of $jids whose message is not stored here are asked of the
    # chat's archive by id (XEP-0313's ids field, as polls FetchPoll asks
    # a poll), once a session each; what comes is stored as a fetched
    # island (message StoreFetched), which OnInserted tells. A chat still
    # syncing waits for its settle, which may bring the message anyway.
    # One query per pin, by its `id` alone, one message: that is the
    # stanza-id where the pinning device had one (RowIds), while an
    # origin-id or an own id is never one of the archive's, and ejabberd
    # answers item-not-found for a whole query naming one (mod_mam_sql
    # counts the ids it holds against those asked); an archive that has
    # not the one asked fails that pin's query alone. A room we are neither
    # in nor have bookmarked is not asked: its service would learn our JID
    # and the ids.
    method FetchUnresolved {jids} {
        foreach jid $jids {
            if {![dict exists $Pins $jid] || [$self Secret $jid]} continue
            if {[IsRoomKey $jid] && ![$self RoomOfOurs $jid]} continue
            if {![catch {$client message Quiet $jid} q] && $q} {
                dict set HeldFetch $jid 1
                continue
            }
            foreach p [dict get $Pins $jid] {
                if {[array size Fetched] >= $MaxFetch} return
                set id [dict get $p id]
                if {[info exists Fetched($jid\n$id)] || [$self PinTs $jid $p] ne ""} continue
                set Fetched($jid\n$id) 1
                if {[catch {$client mam queryChat $jid -ids [list $id] -max 1 \
                        -command [mymethod OnPinFetched $jid $id]} err]} {
                    jlog debug "chatsync $jid: no archive query for pinned $id: $err"
                }
            }
        }
    }

    # Whether room $key (room@service?join) is one we are in, joining, or
    # have bookmarked.
    method RoomOfOurs {key} {
        regsub {\?join$} $key {} room
        set room [jid norm $room]
        if {![catch {$client muc IsKnown $room} in] && $in} { return 1 }
        expr {![catch {$client bookmarks Row $room} bm] && $bm ne ""}
    }

    method OnPinFetched {jid id result} {
        if {[dict exists $result error]} {
            if {[dict getdef $result error_condition {}] eq "feature-not-implemented"} {
                $self FetchAround $jid $id
                return
            }
            jlog debug "chatsync $jid: the archive did not give pinned $id: [dict getdef $result error_condition {}]"
            return
        }
        $client message StoreFetched $jid [dict get $result messages] [list $id]
    }

    # An archive that takes no ids field (one listing no
    # urn:xmpp:mam:2#extended: ejabberd through 26.09) is paged to the
    # pinned message instead (XEP-0313 §4.3: the archive's ids are its RSM
    # ids): the one after it, then the one before that, which is it; with
    # nothing after it, the newest. Only a result under the pinned id is
    # kept (an occupant's or a peer's own ids never stand for it).
    method FetchAround {jid id} {
        if {[catch {$client mam queryChat $jid -after $id -max 1 \
                -command [mymethod OnAfterPinned $jid $id]} err]} {
            jlog debug "chatsync $jid: no archive query after pinned $id: $err"
        }
    }

    method OnAfterPinned {jid id result} {
        if {[dict exists $result error]} {
            jlog debug "chatsync $jid: the archive has nothing after pinned $id: [dict getdef $result error_condition {}]"
            return
        }
        set next [lindex [dict get $result messages] 0]
        set before [expr {$next eq "" ? "" : [xsearch $next -get @id]}]
        if {$next ne "" && ($before eq "" || $before eq $id)} return
        if {[catch {$client mam queryChat $jid -before $before -max 1 \
                -command [mymethod OnPinnedPage $jid $id]} err]} {
            jlog debug "chatsync $jid: no archive query before $before: $err"
        }
    }

    method OnPinnedPage {jid id result} {
        if {[dict exists $result error]} {
            jlog debug "chatsync $jid: the archive did not give pinned $id: [dict getdef $result error_condition {}]"
            return
        }
        set keep [lmap r [dict get $result messages] {
            if {[xsearch $r -get @id] ne $id} continue
            set r
        }]
        if {[llength $keep]} { $client message StoreFetched $jid $keep [list $id] }
    }

    # A sync settled: the chats it held are asked for what is still missing.
    method OnSettled {args} {
        set held [dict keys $HeldFetch]
        set HeldFetch {}
        $self FetchUnresolved $held
    }

    # Kept, published when the change is ours (held while the list on the
    # server is not known), and told for each chat.
    method PinsChanged {jids publish} {
        $client setting set -key $PINS_KEY -value $Pins
        if {$publish} {
            if {[$self Known $NS_PINS]} {
                $self PublishPins
            } else {
                set HeldPins [lsort -unique [concat $HeldPins $jids]]
            }
        }
        foreach jid $jids {
            $client emit chats <PinnedMessages> -jid $jid -pins [$self PinnedMessages -jid $jid]
        }
    }

    method PublishPins {} {
        # An anonymous account's pins stay on this device.
        if {![catch {$client anonymous} anon] && $anon} return
        set node [j pins -ns $NS_PINS {
            dict for {jid list} $Pins {
                if {[$self Secret $jid]} continue
                j chat -jid $jid {
                    foreach p $list {
                        set also [expr {[IsRoomKey $jid] ? {} : [dict getdef $p also {}]}]
                        if {[llength $also]} {
                            j message -id [dict get $p id] -at [EpochToRfc3339 [dict get $p at]] {
                                foreach id $also { j also -id $id }
                            }
                        } else {
                            j message -id [dict get $p id] -at [EpochToRfc3339 [dict get $p at]]
                        }
                    }
                }
            }
        }]
        set payload [$self StatePayloadOut $NS_PINS $node]
        $client pubsub publishPrivate $NS_PINS [j item -id $MUTE_ITEM { j #as-is $payload }] \
            [::xmpp::client::pte_seal::privateOptions 1] [mymethod OnPublishResult pins]
    }

    method OnPinsResult {stanza} {
        set state known
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                set state [$self ApplyPinsItem $itemNode]
            }
        }
        $self PinsState {*}$state
    }

    # Whether a list of ours may go up over what $node holds.
    method Known {node} {
        expr {![dict exists $NodeState $node] || [dict get $NodeState $node] eq "known"}
    }

    # A list not readable here (sealed by an own device still listed, but
    # not to this one) holds what changes here until another device seals
    # it again to this one (a device that connects seals for the
    # devices its item misses). One that never does -- the phone the user
    # replaced -- is listed for PruneIdleOwn's 30 days, or until the user
    # removes it: once its device is no longer one of ours (the own list
    # does not name it), the item is nobody's, and what is held goes up
    # over it, merged with the list here. Never on a timer: the lists
    # replace whole, so a list published over one this device never read
    # resets every entry it lacks on every other device. $signer is the
    # item's signing
    # device ("" when unknown); the state the node is in after it.
    method UnreadableSigner {node state signer} {
        if {$state ne "unreadable"} {
            dict unset UnreadSigner $node
            return $state
        }
        if {$signer ne ""} { dict set UnreadSigner $node $signer }
        set signer [dict getdef $UnreadSigner $node ""]
        if {$signer eq "" || [catch {$client omemo handle} h] || $h eq "" || [$h mayBeOwn $signer]} {
            return unreadable
        }
        set held [expr {$node eq $NS_MUTE ? $HeldMutes : $HeldPins}]
        jlog inform "chatsync: the [expr {$node eq $NS_MUTE ? {mute list} : {pins list}}] on the server\
            was sealed by a device of ours no longer listed ($signer) and is not readable here;\
            [llength $held] chat(s) changed here go up over it"
        dict unset UnreadSigner $node
        return known
    }

    # The pins node's list is now known, or not readable here: what changed
    # here meanwhile goes up once it is known (ApplyPinsItem put it back
    # over a list it applied).
    method PinsState {state {signer ""}} {
        # Pins may name messages not stored here (yet): another device's,
        # or ones kept from before this session.
        $self FetchUnresolved [dict keys $Pins]
        set state [$self UnreadableSigner $NS_PINS $state $signer]
        dict set NodeState $NS_PINS $state
        if {$state ne "known" || ![llength $HeldPins]} return
        set HeldPins {}
        $self PublishPins
    }

    method OnPinsEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        set eventNode [lindex $eventNodes 0]
        if {[llength [xsearch $eventNode purge]] || [llength [xsearch $eventNode delete]]} {
            $self PinsState {*}[$self ApplyPinsItem {}]
            return
        }
        xsearch $eventNode items item -script itemNode {
            $self PinsState {*}[$self ApplyPinsItem $itemNode]
        }
    }

    # The remote list is the truth, as the mute list's is, but for the
    # chats changed here while it was not known; every chat whose pins
    # moved is told. The node's state after it (PinsState).
    method ApplyPinsItem {itemNode} {
        lassign [$self StatePayloadIn $NS_PINS $itemNode pins "the pins list"] status pinsNode ts
        dict unset KeptItems $NS_PINS
        if {$status eq "unreadable"} {
            dict set KeptItems $NS_PINS $itemNode
            return [list unreadable $pinsNode]
        }
        if {$status ne "apply"} { return known }
        if {$ts > 0} { $self SetStamp $NS_PINS $ts }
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
                    set p [dict create id $id at $at]
                    # At most MaxAlso, and none in a room (RowIds).
                    set also {}
                    if {![IsRoomKey $jid]} {
                        xsearch $m also -script a {
                            set aid [xsearch $a -get @id]
                            if {$aid ne "" && $aid ne $id && $aid ni $also
                                    && [llength $also] < $MaxAlso} { lappend also $aid }
                        }
                    }
                    if {[llength $also]} { dict set p also $also }
                    lappend list $p
                }
                if {[llength $list]} { dict set remote $jid $list }
            }
        }
        foreach jid $HeldPins {
            if {[dict exists $Pins $jid]} {
                dict set remote $jid [dict get $Pins $jid]
            } else {
                dict unset remote $jid
            }
        }
        dict for {jid list} $Pins {
            if {[$self Secret $jid]} { dict set remote $jid $list }
        }
        set moved {}
        foreach jid [lsort -unique [concat [dict keys $Pins] [dict keys $remote]]] {
            if {[dict getdef $Pins $jid {}] ne [dict getdef $remote $jid {}]} { lappend moved $jid }
        }
        set Pins $remote
        if {[llength $moved]} { $self PinsChanged $moved 0 }
        return known
    }

    # -- mute ------------------------------------------------------------

    # Whether a policy was ever set for the chat (here or on another
    # device): notify's precedence puts it above a room's XEP-0492 setting.
    method hasPolicy {jid} { dict exists $Mutes $jid }

    # Every chat a policy was set for, rooms as room@service?join.
    method policyChats {} { dict keys $Mutes }

    # A room's mute is a mute: its mentions stop alerting too, and the
    # push lists hold it as muted rather than mentions-only (push.tcl
    # MuteLists, notify ownLevel) -- unless -mentions 1 (since 1.0.5) keeps
    # them through: muted with mentions, "mentions only", for the time
    # given. A room's mute with an end records the level the room had
    # (notify Back: `all` for every message, `mentions` for mentions only;
    # a mute over a mute that has not ended keeps the first one's), so it
    # lapses back to that and not to the room's default. Unmute lands on
    # the default (below). A 1:1 chat's mentions flag plays no part in its
    # alerts (ownLevel) and is kept as it was; -mentions is ignored there.
    tackymethod Mute {args} {
        array set opts {-until never -mentions 0}
        array set opts $args
        set jid $opts(-jid)
        set pol [$client notify get -chat $jid]
        set until [UntilToEpoch $opts(-until)]
        if {[string match {*\?join} $jid]} {
            set mentions [AsBool $opts(-mentions)]
            set back ""
            if {[string is entier -strict $until]} {
                if {[string is entier -strict [$client notify Until $jid]]} {
                    set back [$client notify Back $jid]
                } elseif {![dict get $pol muted] && [dict getdef $pol quiet 0]} {
                    set back quiet
                } elseif {![dict get $pol muted]} {
                    set back all
                } elseif {[dict get $pol mentions]} {
                    set back mentions
                } else {
                    set back none
                }
            }
            $client notify SetBack $jid $back
        } else {
            set mentions [dict get $pol mentions]
        }
        $client notify set -chat $jid -muted 1 -mentions $mentions -until $until
        return [$client notify get -chat $jid]
    }

    # Unmute lands on the kind's default (tacky_notify::DefaultPolicy): a
    # 1:1 chat unmuted, a room muted with mentions through -- the room was
    # never on "every message" before the mute, and a mute's lapse ends the
    # same way (notify.tcl OwnPolicy). A room that should alert on all of
    # its traffic is set so with `notify set -muted 0`.
    tackymethod Unmute {args} {
        array set opts $args
        set jid $opts(-jid)
        set default [::tacky_notify::DefaultPolicy $jid]
        $client notify set -chat $jid -muted [dict get $default muted] \
            -mentions [dict get $default mentions] -quiet 0 -until ""
        return [$client notify get -chat $jid]
    }

    # never | <seconds from now> | RFC 3339 -> never | epoch seconds
    proc UntilToEpoch {until} {
        if {$until eq "" || $until eq "never"} { return never }
        if {[string is entier -strict $until]} {
            return [expr {[tacky::clock seconds] + $until}]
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
        array set opts {-jid "" -muted 0 -mentions 1 -quiet 0 -until ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        set until $opts(-until)
        if {$until ni {"" never} && ![string is entier -strict $until]} {
            catch {set until [Rfc3339ToEpoch $until]}
        }
        dict set Mutes $opts(-jid) [dict create muted [AsBool $opts(-muted)] \
            mentions [AsBool $opts(-mentions)] until $until]
        if {[AsBool $opts(-quiet)]} { dict set Mutes $opts(-jid) quiet 1 }
        set back [$client notify Back $opts(-jid)]
        if {$back ne ""} { dict set Mutes $opts(-jid) back $back }
        $self SaveMutes
        if {$Applying} return
        if {[$self Secret $opts(-jid)]} return
        if {![$self Known $NS_MUTE]} {
            set HeldMutes [lsort -unique [concat $HeldMutes [list $opts(-jid)]]]
            return
        }
        $self PublishMutes
    }

    # A mute whose end has passed goes out as what the lapse made of it
    # (notify get, the expiry applied: the kind's default, or the level the
    # room had before, back), never as the mute it was with the end cut
    # off, which another device would read as a mute for good; the mirror
    # follows. A mute still running carries its back.
    method PublishMutes {} {
        # An anonymous account's mutes stay on this device.
        if {![catch {$client anonymous} anon] && $anon} return
        set now [tacky::clock seconds]
        set lapsed 0
        set node [j chats -ns $NS_MUTE {
            dict for {jid pol} $Mutes {
                if {[$self Secret $jid]} continue
                set until [dict get $pol until]
                if {[string is entier -strict $until]} {
                    if {$until <= $now} {
                        set pol [$client notify get -chat $jid]
                        dict set pol until ""
                        dict unset pol back
                        # The mirror keeps quiet only when it is on (OnSettings).
                        if {![dict getdef $pol quiet 0]} { dict unset pol quiet }
                        dict set Mutes $jid $pol
                        set lapsed 1
                        set until ""
                    } else {
                        set until [EpochToRfc3339 $until]
                    }
                }
                set attrs [list -jid $jid -muted [dict get $pol muted] -mentions [dict get $pol mentions]]
                # quiet on every chat that is not muted, 0 too: a list
                # without it is an older device's (ApplyMuteItem).
                if {![dict get $pol muted]} { lappend attrs -quiet [dict getdef $pol quiet 0] }
                if {$until ne ""} { lappend attrs -until $until }
                if {$until ni {"" never} && [dict getdef $pol back ""] ne ""} {
                    lappend attrs -back [dict get $pol back]
                }
                j chat {*}$attrs
            }
        }]
        if {$lapsed} { $self SaveMutes }
        set payload [$self StatePayloadOut $NS_MUTE $node]
        $client pubsub publishPrivate $NS_MUTE [j item -id $MUTE_ITEM { j #as-is $payload }] \
            [::xmpp::client::pte_seal::privateOptions 1] [mymethod OnPublishResult mutes]
    }

    # What goes in the item of a single-item state node (mutes, pins):
    # $payload sealed under PTE (pte_seal seal) when this device has an OMEMO
    # identity to seal with, else $payload in clear -- said once a
    # connection -- so a device without OMEMO does not lose the sync.
    #
    # Sealed, the list is stamped past both the clock and the stamp here (a
    # list applied from a device whose clock runs ahead), and that is the
    # stamp here now: the node's list goes back to being applied only when
    # newer.
    method StatePayloadOut {node payload} {
        set ts [expr {max([tacky::clock microseconds], [$self StampOf $node] + 1)}]
        set sealed [$client pte_seal seal $node $MUTE_ITEM $ts \
            [::tacky::core::xml::write $payload]]
        if {$sealed ne ""} {
            $self SetStamp $node $ts
            return $sealed
        }
        if {!$PlainLogged} {
            set PlainLogged 1
            jlog inform "chatsync: the mute list and the pins go out unsealed: no OMEMO identity to seal them with"
        }
        return $payload
    }

    # Whether this device has an OMEMO identity to seal and check with.
    # ... or will seal: a fresh install whose OMEMO identity is still being
    # made (its own lists not answered yet) takes no cleartext list either,
    # since its first change would seal and sign it for every device.
    method Sealing {} {
        if {[catch {$client omemo handle} h]} { return 0 }
        if {$h ne ""} { return 1 }
        expr {![catch {$client omemo identity_pending} p] && $p}
    }

    # The stamp of $node's list here, 0 for none; and setting it, kept in
    # the account's settings.
    method StampOf {node} { dict getdef $Stamps $node 0 }

    method SetStamp {node ts} {
        dict set Stamps $node $ts
        $client setting set -key [dict get $STAMP_KEYS $node] -value $ts
    }

    # The payload of an item of a single-item state node as this device
    # applies it: {apply NODE TS} for the <$tag/> of $node's namespace the
    # item's PTE envelope opened to, stamped TS, or that it carries in clear
    # (an older client's, or a device's without OMEMO: TS 0); {apply "" 0}
    # for an item with neither, or none at all ($itemNode "": a purge), the
    # list emptied; {skip "" 0} for an envelope that was refused or does
    # not open here, which changes nothing (logged with one fixed reason,
    # never the content), {unreadable "" 0} for one that is merely not
    # sealed to this device.
    #
    # The replay rule (as the synced lists', pte_seal.tcl): a sealed list is
    # applied only when its stamp, which the signature covers, is newer than
    # the one here, so the server cannot hand back an older list of ours (an
    # "unmute" from before the mute); an equal one is ours, or the same list
    # sealed again for a new device. What carries no stamp -- a list in
    # clear, an item with neither, a purge -- is applied only while no stamp
    # is kept here and this device has no OMEMO identity: a device that has
    # read or sealed a list has nothing older to learn from one, one that
    # seals would sign what it took for every device, and the server can
    # write one of those as it likes. Either ignored is {skip}; one
    # unstamped is logged.
    method StatePayloadIn {node itemNode tag what} {
        set enc [expr {$itemNode eq "" ? "" : [::xmpp::client::pte::find $itemNode]}]
        if {$enc eq ""} {
            if {[$self StampOf $node] > 0} {
                jlog inform "chatsync: $what on the server was ignored: not stamped, and a newer list was read here"
                return {skip "" 0}
            }
            # A device with an OMEMO identity seals its own lists, and the
            # next change here would seal, stamp and sign whatever it took
            # in clear for every device: a list in clear, an empty item or
            # a purge, which the server can write as it likes, is never
            # taken here, stamp or none.
            if {[$self Sealing]} {
                jlog inform "chatsync: $what on the server was ignored: not sealed, and this device seals"
                return {skip "" 0}
            }
            if {$itemNode eq ""} { return {apply "" 0} }
            return [list apply [lindex [xsearch $itemNode $tag -ns $node] 0] 0]
        }
        if {[catch {$client pte_seal pteEnvelope $enc} sealed]} {
            jlog inform "chatsync: $what on the server was refused: $sealed"
            return {skip "" 0}
        }
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        if {$ts <= 0} {
            jlog inform "chatsync: $what on the server was refused: no stamp"
            return {skip "" 0}
        }
        if {$ts <= [$self StampOf $node]} {
            # Every drop is logged, as the others are: a replay of an older list,
            # or the one here again.
            if {$ts < [$self StampOf $node]} {
                jlog debug "chatsync: $what on the server is older than the one here (stamp $ts), not applied"
            } else {
                jlog debug "chatsync: $what on the server is the one here (stamp $ts), not applied again"
            }
            return {skip "" 0}
        }
        if {[catch {$client pte_seal openPte $node [xsearch $itemNode -get @id] $enc} r opts]} {
            if {[lindex [dict get $opts -errorcode] 1] eq "UNREADABLE"} {
                jlog debug "chatsync: $what on the server is not readable here: $r"
                if {![$client pte_seal sealedToMe $sealed]} { $self ScheduleRefetch }
                # Its signing device, for UnreadableSigner.
                set by [xsearch [lindex [xsearch $sealed sig] 0] -get @by]
                if {![::xmpp::client::pte_seal::isDeviceId $by]} { set by "" }
                return [list unreadable $by 0]
            } else {
                jlog inform "chatsync: $what on the server was refused: $r"
            }
            return {skip "" 0}
        }
        set xml [lindex $r 1]
        if {[catch {::tacky::core::xml::parse $xml} payload]
                || [dict get $payload tag] ne $tag || [dict get $payload ns] ne $node} {
            jlog inform "chatsync: $what on the server was not read: not a <$tag/> of $node"
            return {skip "" 0}
        }
        return [list apply $payload $ts]
    }

    method OnPublishResult {what stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [::xmpp::client::pte_seal::errorCondition $stanza]
        # No PEP, or none we may keep private: local-only, said once.
        if {$condition in {feature-not-implemented service-unavailable}} {
            if {$NoPepLogged} return
            set NoPepLogged 1
        }
        jlog inform "chatsync: could not publish $what: $condition"
    }

    method OnMuteResult {stanza} {
        set state known
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                set state [$self ApplyMuteItem $itemNode]
            }
        }
        $self MutesState {*}$state
    }

    # As PinsState, for the mute list.
    method MutesState {state {signer ""}} {
        set state [$self UnreadableSigner $NS_MUTE $state $signer]
        dict set NodeState $NS_MUTE $state
        if {$state ne "known" || ![llength $HeldMutes]} return
        set HeldMutes {}
        $self PublishMutes
    }

    method OnMuteEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        set eventNode [lindex $eventNodes 0]
        # The list emptied or gone: every chat back to its kind's default.
        if {[llength [xsearch $eventNode purge]] || [llength [xsearch $eventNode delete]]} {
            $self MutesState {*}[$self ApplyMuteItem {}]
            return
        }
        xsearch $eventNode items item -script itemNode {
            $self MutesState {*}[$self ApplyMuteItem $itemNode]
        }
    }

    # The remote list is the truth: every listed chat takes its policy, and
    # a chat we listed that the remote no longer lists returns to the
    # default of its kind (a room muted with mentions, a 1:1 chat unmuted).
    # An entry whose jid is no chat JID is dropped: the list goes on to the
    # push server (push.tcl) and into the account's settings as it is.
    # A chat changed here while the list was not known keeps its policy
    # (HeldMutes). The node's state after it (MutesState).
    method ApplyMuteItem {itemNode} {
        lassign [$self StatePayloadIn $NS_MUTE $itemNode chats "the mute list"] status chatsNode ts
        dict unset KeptItems $NS_MUTE
        if {$status eq "unreadable"} {
            dict set KeptItems $NS_MUTE $itemNode
            return [list unreadable $chatsNode]
        }
        if {$status ne "apply"} { return known }
        if {$ts > 0} { $self SetStamp $NS_MUTE $ts }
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
                # quiet (since 1.3.0): only on a chat that is not muted. A
                # device older than it leaves the attribute off when it
                # republishes the list: a chat it did not change keeps the
                # quiet this device has.
                set quiet [xsearch $chatNode -get @quiet]
                if {$quiet eq "" && [dict exists $Mutes $jid]} {
                    set mine [dict get $Mutes $jid]
                    if {[dict get $mine muted] == [dict get $remote $jid muted]
                            && [dict get $mine mentions] == [dict get $remote $jid mentions]} {
                        set quiet [dict getdef $mine quiet 0]
                    }
                }
                if {[AsBool $quiet] && ![dict get $remote $jid muted]} {
                    dict set remote $jid quiet 1
                }
                set back [xsearch $chatNode -get @back]
                if {$back in {all quiet mentions none} && [string is entier -strict $until]
                        && [string match {*\?join} $jid]} {
                    dict set remote $jid back $back
                } elseif {$back eq "" && [dict exists $Mutes $jid]} {
                    # A device older than back republishes the whole list
                    # (a mute of some other chat) with it left off: a mute
                    # it did not change keeps the back this device has.
                    set mine [dict get $Mutes $jid]
                    if {[dict getdef $mine back ""] ne ""
                            && [dict get $mine muted] == [dict get $remote $jid muted]
                            && [dict get $mine mentions] == [dict get $remote $jid mentions]
                            && [dict get $mine until] eq $until} {
                        dict set remote $jid back [dict get $mine back]
                    }
                }
            }
        }
        foreach jid $HeldMutes {
            if {[dict exists $Mutes $jid]} { dict set remote $jid [dict get $Mutes $jid] }
        }
        dict for {jid pol} $Mutes {
            if {[$self Secret $jid]} { dict set remote $jid $pol }
        }
        set Applying 1
        dict for {jid pol} $remote {
            $client notify SetBack $jid [dict getdef $pol back ""]
            $client notify set -chat $jid -muted [dict get $pol muted] \
                -mentions [dict get $pol mentions] -quiet [dict getdef $pol quiet 0] \
                -until [dict get $pol until]
        }
        foreach jid [dict keys $Mutes] {
            if {[dict exists $remote $jid]} continue
            set room [string match {*\?join} $jid]
            $client notify set -chat $jid -muted $room -mentions 1 -quiet 0 -until ""
            dict unset Mutes $jid
        }
        set Applying 0
        set Mutes $remote
        $self SaveMutes
        return known
    }

    # -- chat styles (https://ns.another.im/chatstyle/0, docs/protocol/chatstyle-0.md) --
    #
    # The style a user chose for a chat (or, under the chat "", for every
    # chat without one), kept in the account's settings (chatsync_styles,
    # its stamp chatsync_styles_ts) and synced as one of pte_seal's lists.
    # A secret chat's style is this device's alone, as its pins are. The
    # picture goes up encrypted to the personal storage; its reference
    # goes on the style once it is there, the rest of the style at once.

    # set_style ?-jid J? ?-wallpaper W? ?-accent C? ?-dim D? ?-blur B?
    # ?-image PATH?: the options given change, the others stay. Answers
    # the chat's style (-command), with -image once the picture is up;
    # a picture that cannot go up fails the call in words (-onerror),
    # the rest of the style applied all the same.
    method SetStyle {args} {
        set cmd [dict getdef $args -command ""]
        set ecb [tacky_onerror $client chats set_style $cmd [dict getdef $args -onerror ""]]
        set jid [StyleJid $args]
        set style [dict getdef $Styles $jid {}]
        set publish ""
        set path [dict getdef $args -image ""]
        set wallpaper ""
        if {[dict exists $args -wallpaper]} {
            set wallpaper [dict get $args -wallpaper]
            if {$wallpaper ni {pattern plain image none}} {
                error "the wallpaper is pattern, plain, image or none, not \"$wallpaper\""
            }
        } elseif {$path ne ""} {
            set wallpaper image
        }
        if {$path ne "" && $wallpaper ne "image"} {
            error "a picture (-image) goes with the wallpaper image, not $wallpaper"
        }
        if {$wallpaper eq "image" && $path eq "" && ![dict exists $style image]} {
            error "the wallpaper image needs a picture: give -image PATH"
        }
        set info ""
        if {$path ne ""} { set info [CheckImage $path] }
        if {[dict exists $args -accent]} {
            set accent [dict get $args -accent]
            if {$accent eq ""} {
                dict unset style accent
            } else {
                dict set style accent [NormAccent $accent]
            }
        }
        foreach k {dim blur} {
            if {![dict exists $args -$k]} continue
            set v [string trim [dict get $args -$k]]
            if {$v eq ""} {
                dict unset style $k
            } elseif {[UnitOk $v]} {
                dict set style $k $v
            } else {
                error "$k is a number from 0 to 1, not \"$v\""
            }
        }
        # The account's colour among our accounts (the default only, never
        # published to contacts): how the user tells their accounts apart.
        if {[dict exists $args -color]} {
            if {$jid ne ""} { error "color is the account's, not a chat's: give no -jid" }
            set v [string trim [dict get $args -color]]
            if {$v eq ""} {
                dict unset style color
            } elseif {[regexp {^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$} $v]} {
                dict set style color [string tolower $v]
            } else {
                error "the color is a colour as #rrggbb, not \"$v\""
            }
        }
        # The account's name among our accounts (the default only, never
        # published either): what the user calls it where their accounts
        # are told apart, in place of the host's own derivation.
        if {[dict exists $args -label]} {
            if {$jid ne ""} { error "label is the account's, not a chat's: give no -jid" }
            set v [LabelNorm [dict get $args -label]]
            if {$v eq ""} {
                dict unset style label
            } elseif {[string length $v] <= $MAX_LABEL} {
                dict set style label $v
            } else {
                error "the label is at most $MAX_LABEL characters"
            }
        }
        # Whether the host publishes the account's accent and background
        # to contacts (profile-style-0.md; the default only): the flag,
        # synced, never a publish of libtacky's own.
        if {[dict exists $args -publish]} {
            if {$jid ne ""} { error "publish is the account's, not a chat's: give no -jid" }
            set v [string trim [dict get $args -publish]]
            if {$v eq ""} { set v 0 }
            if {![string is boolean -strict $v]} {
                error "publish is 0 or 1, not \"[dict get $args -publish]\""
            }
            set publish [expr {$v ? 1 : 0}]
        }
        # Which look the chat is drawn in (a chat only): the contact's
        # published one, the account's default, or this entry's own.
        if {[dict exists $args -look]} {
            if {$jid eq ""} { error "look is a chat's, not the account's: give -jid" }
            set v [string trim [dict get $args -look]]
            if {$v eq ""} {
                dict unset style look
            } elseif {$v ni {theirs default own}} {
                error "the look is theirs, default or own, not \"$v\""
            } elseif {$v eq "theirs" && [IsRoomJid $jid]} {
                error "a room has no look of its own to take: theirs is for a one-to-one chat"
            } else {
                dict set style look $v
            }
        }
        # The picture's reference comes with its upload; until then the
        # wallpaper is what it was.
        if {$wallpaper ni {"" image}} {
            dict set style wallpaper $wallpaper
            dict unset style image
        } elseif {$wallpaper eq "image" && $path eq ""} {
            dict set style wallpaper image
        }
        # A change of wallpaper takes over from a picture still going up.
        if {$wallpaper ne ""} { dict unset ImageJobs $jid }
        set new $Styles
        if {[dict size $style]} { dict set new $jid $style } else { dict unset new $jid }
        $self CheckBounds $new $jid
        if {$publish ne ""} { $self SetPublish $publish }
        $self SetStyles $new [list $jid]
        if {$path ne ""} {
            $self StartImage $jid $info $path $cmd $ecb
            return ""
        }
        return [Reply $cmd [$self Style -jid $jid]]
    }

    # clear_style ?-jid J?: the chat back to no style of its own (no -jid:
    # the account's default gone). A picture on the storage stays there.
    method ClearStyle {args} {
        set jid [StyleJid $args]
        dict unset ImageJobs $jid
        if {[dict exists $Styles $jid]} {
            set new $Styles
            dict unset new $jid
            $self SetStyles $new [list $jid]
        }
        return [Reply [dict getdef $args -command ""] ""]
    }

    # style ?-jid J?: the chat's style as a host sees it (StyleView), {}
    # for none.
    method Style {args} {
        set jid [StyleJid $args]
        set entry [$self Entry $jid]
        set out [expr {[dict size $entry] ? [$self StyleView $entry] : {}}]
        return [Reply [dict getdef $args -command ""] $out]
    }

    # The entry of $jid as a host sees it: the default's with the publish
    # flag (its own item) when on.
    method Entry {jid} {
        set entry [dict getdef $Styles $jid {}]
        if {$jid eq "" && $Publish} { dict set entry publish 1 }
        return $entry
    }

    # styles: every style, the account's default (jid "") first, then by
    # chat JID.
    method Styles {args} {
        return [Reply [dict getdef $args -command ""] [$self StylesView]]
    }

    method StylesView {} {
        set out {}
        set jids [dict keys $Styles]
        if {$Publish} { lappend jids "" }
        foreach jid [lsort -unique $jids] {
            lappend out [dict merge [dict create jid $jid] [$self StyleView [$self Entry $jid]]]
        }
        return $out
    }

    # What Chat.style carries for a chat row: its own style, "" for none.
    method styleFor {jid} {
        if {$jid eq "" || ![dict exists $Styles $jid]} { return "" }
        return [$self StyleView [dict get $Styles $jid]]
    }

    # A style as the host sees it: the picture left out when its host is
    # none of ours (Refused); once fetched, `path` (the plaintext file, ""
    # when the file store keeps it encrypted: `file read -url`) and
    # `encrypted`.
    method StyleView {style} {
        set v {}
        foreach k {wallpaper accent dim blur color label publish look} {
            if {[dict exists $style $k]} { dict set v $k [dict get $style $k] }
        }
        if {[dict exists $style image]} {
            set img [dict get $style image]
            set url [dict get $img url]
            if {![dict exists $Refused $url]} {
                if {![catch {$client file describe -url $url} d] && [dict get $d downloaded]} {
                    dict set img path [dict get $d localpath]
                    dict set img encrypted [dict get $d encrypted]
                }
                dict set v image $img
            }
        }
        return $v
    }

    proc Reply {cmd value} {
        if {$cmd ne ""} {
            {*}$cmd $value
            return ""
        }
        return $value
    }

    # The chat a style call names: "" (no -jid) for the account's
    # default, else a chat JID as the chat list keys it.
    proc StyleJid {opts} {
        set jid [dict getdef $opts -jid ""]
        if {$jid ne "" && ![IsChatJid $jid]} {
            error "not a chat: $jid"
        }
        return $jid
    }

    # #rgb or #rrggbb, lower-cased, or auto; an error in words otherwise.
    proc NormAccent {accent} {
        set a [string trim $accent]
        if {$a eq "auto"} { return auto }
        if {[regexp {^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$} $a]} { return [string tolower $a] }
        error "the accent is a colour as #rrggbb, or auto, not \"$accent\""
    }

    # A number from 0 to 1, as dim and blur are, within the attribute bound.
    proc UnitOk {v} {
        expr {[string length $v] <= 64 && [string is double -strict $v]
            && ![catch {expr {$v >= 0.0 && $v <= 1.0}} ok] && $ok}
    }

    # The picture at $path checked: a JPEG, PNG or WebP of at most 4 MiB
    # read off its own bytes (never its name). {type ext width height size
    # hash}, hash its plaintext's sha-256 as `sha-256:BASE64`.
    proc CheckImage {path} {
        if {![file isfile $path] || ![file readable $path]} {
            error "the picture is not a readable file: [file tail $path]"
        }
        set size [file size $path]
        if {$size == 0} { error "the picture is empty: [file tail $path]" }
        if {$size > $MAX_IMAGE} {
            error "the picture is $size bytes, at most $MAX_IMAGE (4 MiB): scale it down first"
        }
        set bytes [read_file $path]
        set info [::tacky_stickers::ImageInfo $bytes]
        set type [lindex $info 0]
        if {![dict exists $IMAGE_TYPES $type]} {
            error "the picture is not a JPEG, PNG or WebP image: [file tail $path]"
        }
        dict create type $type ext [dict get $IMAGE_TYPES $type] \
            width [lindex $info 1] height [lindex $info 2] size $size \
            hash sha-256:[binary encode base64 [hash_digest sha-256 $bytes]]
    }

    # The bounds a list of styles must keep (chatstyle-0.md §6), with $jid
    # the chat that changed: an error in words, nothing changed, otherwise.
    method CheckBounds {styles jid} {
        set chats [dict size $styles]
        if {[dict exists $styles ""]} { incr chats -1 }
        if {$chats > $MAX_STYLES && ![dict exists $Styles $jid]} {
            error "at most $MAX_STYLES chats have a style of their own: clear one first"
        }
        set bytes [string length [encoding convertto utf-8 [StylesXml [$self SyncedStyles $styles]]]]
        if {$bytes > $MAX_ITEM} {
            error "the chat styles would not fit one item ($bytes bytes, at most $MAX_ITEM)"
        }
    }

    # The styles the node carries: every one but a secret chat's.
    method SyncedStyles {styles} {
        dict filter $styles script {jid style} {
            expr {$jid eq "" || ![$self Secret $jid]}
        }
    }

    # The list's stamp, 0 for none.
    method stylesTs {} {
        set ts [$client setting get -key $STYLES_TS_KEY]
        expr {[string is entier -strict $ts] && $ts > 0 ? $ts : 0}
    }

    # A change here: kept, stamped past both the clock and the list's
    # stamp and published when the synced part moved (only a secret
    # chat's: kept, unstamped), and each chat's row said again.
    method SetStyles {new jids} {
        set moved [expr {[$self SyncedStyles $new] ne [$self SyncedStyles $Styles]}]
        set Styles $new
        $client setting set -key $STYLES_KEY -value $Styles
        if {$moved} {
            set ts [$self stylesTs]
            set now [tacky::clock microseconds]
            $client setting set -key $STYLES_TS_KEY -value [expr {$now > $ts ? $now : $ts + 1}]
            catch {$client pte_seal publish chatstyle}
        }
        foreach jid $jids { $self EmitRow $jid }
    }

    method EmitRow {jid} {
        if {$jid ne ""} { catch {$client chatlist EmitIfChat $jid} }
    }

    # {ts xml}: what goes to the node.
    method StylesItem {} {
        list [$self stylesTs] [StylesXml [$self SyncedStyles $Styles]]
    }

    # The <styles/> of $styles: the chats by JID, the account's default
    # last.
    proc StylesXml {styles} {
        set order [lsort [lsearch -all -inline -not -exact [dict keys $styles] ""]]
        if {[dict exists $styles ""]} { lappend order "" }
        ::tacky::core::xml::write [j styles -ns $NS_STYLE {
            foreach jid $order {
                set style [dict get $styles $jid]
                set attrs {}
                if {$jid ne ""} { lappend attrs -jid $jid }
                foreach k {wallpaper accent dim blur color label look} {
                    if {[dict exists $style $k]} { lappend attrs -$k [dict get $style $k] }
                }
                if {[dict exists $style image]} {
                    set img [dict get $style image]
                    j chat {*}$attrs {
                        j image -url [dict get $img url] -type [dict get $img type] \
                            -size [dict get $img size] -width [dict get $img width] \
                            -height [dict get $img height] -hash [dict get $img hash]
                    }
                } else {
                    j chat {*}$attrs
                }
            }
        }]
    }

    # A newer list from the node (pte_seal checked its seal, signer and
    # stamp): it replaces the styles here whole, this device's secret
    # chats keeping theirs; every row whose style moved is said again, and
    # the whole list as chats <ChatStyles>. An entry whose jid is no chat
    # JID, a repeated one, and any past the 500th are left out, and so is
    # an attribute out of its bounds; an error for XML that is no such list.
    method ApplyStylesItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "styles" || [dict get $node ns] ne $NS_STYLE} {
            error "not a list of $NS_STYLE"
        }
        set remote {}
        set legacyPublish 0
        xsearch $node chat -script chatNode {
            set jid [xsearch $chatNode -get @jid]
            if {$jid ne "" && [dict size [dict remove $remote ""]] >= $MAX_STYLES} continue
            if {$jid ne "" && ![IsChatJid $jid]} continue
            if {[dict exists $remote $jid]} continue
            set style [ReadStyle $chatNode]
            # The colour, the label and the publish flag are the account
            # default's only, a look a chat's only (theirs not a room's).
            if {$jid ne ""} {
                set style [dict remove $style color label publish]
                if {[dict getdef $style look ""] eq "theirs" && [IsRoomJid $jid]} {
                    dict unset style look
                }
            } else {
                dict unset style look
                # A dev build's flag on the list: its own item's now.
                if {[dict exists $style publish]} { set legacyPublish 1 }
                dict unset style publish
            }
            if {[dict size $style]} { dict set remote $jid $style }
        }
        if {![string is entier -strict $ts] || $ts <= [$self stylesTs]} { return 0 }
        dict for {jid style} $Styles {
            if {$jid ne "" && [$self Secret $jid]} { dict set remote $jid $style }
        }
        set before $Styles
        set Styles $remote
        $client setting set -key $STYLES_KEY -value $Styles
        $client setting set -key $STYLES_TS_KEY -value $ts
        # Read once as the flag while its own item is absent here (neither
        # chosen nor read): the list's later edits never move it.
        if {$legacyPublish && [$self publishTs] == 0} {
            $self KeepPublish 1 $PUBLISH_MOVED_TS
            catch {$client pte_seal publish style-publish}
        }
        foreach jid [lsort -unique [concat [dict keys $before] [dict keys $remote]]] {
            if {[dict getdef $before $jid {}] ne [dict getdef $remote $jid {}]} { $self EmitRow $jid }
        }
        $client emit chats <ChatStyles> -styles [$self StylesView]
        $self FetchMissing
        return 0
    }

    # -- the publish flag ------------------------------------------------

    # The flag and its stamp from the settings. A store of a 1.3.0-rc7 dev
    # build kept it on the default entry: taken from there once, while no
    # flag of its own is kept, with a stamp older than any explicit flip,
    # and the entry no longer carries it (its list's stamp unchanged: the
    # next edit sends the list without it).
    method LoadPublish {} {
        set raw [$client setting get -key $PUBLISH_KEY]
        set Publish [expr {$raw eq "1" ? 1 : 0}]
        if {![dict exists $Styles ""] || ![dict exists [dict get $Styles ""] publish]} return
        set entry [dict get $Styles ""]
        if {$raw ni {0 1} && [dict get $entry publish] in {1 true}} {
            $self KeepPublish 1 $PUBLISH_MOVED_TS
        }
        dict unset entry publish
        if {[dict size $entry]} { dict set Styles "" $entry } else { dict unset Styles "" }
        $client setting set -key $STYLES_KEY -value $Styles
    }

    # The flag's stamp, 0 for none (never chosen, never read).
    method publishTs {} {
        set ts [$client setting get -key $PUBLISH_TS_KEY]
        expr {[string is entier -strict $ts] && $ts > 0 ? $ts : 0}
    }

    method KeepPublish {on ts} {
        set Publish $on
        $client setting set -key $PUBLISH_KEY -value $on
        $client setting set -key $PUBLISH_TS_KEY -value $ts
    }

    # An explicit choice here (set_style -publish): stamped past both the
    # clock and the flag's stamp, the same value again included, and
    # published.
    method SetPublish {on} {
        set ts [$self publishTs]
        set now [tacky::clock microseconds]
        $self KeepPublish $on [expr {$now > $ts ? $now : $ts + 1}]
        catch {$client pte_seal publish style-publish}
    }

    # {ts xml}: what goes to the node.
    method PublishItem {} {
        list [$self publishTs] [::tacky::core::xml::write [j publish -ns $NS_PUBLISH -on $Publish]]
    }

    # A newer flag from another device of ours (pte_seal checked its seal,
    # signer and stamp): taken with its stamp, and the styles said again
    # (chats <ChatStyles>) when it moved; an error for XML that is no flag.
    method ApplyPublishItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "publish" || [dict get $node ns] ne $NS_PUBLISH} {
            error "not a flag of $NS_PUBLISH"
        }
        set v [xsearch $node -get @on]
        if {$v ni {0 1 true false}} { error "not a flag of $NS_PUBLISH" }
        if {![string is entier -strict $ts] || $ts <= [$self publishTs]} { return 0 }
        set on [expr {$v in {1 true} ? 1 : 0}]
        set was $Publish
        $self KeepPublish $on $ts
        if {$on != $was} { $client emit chats <ChatStyles> -styles [$self StylesView] }
        return 0
    }

    # An account's label as kept: control characters out, white space
    # runs one space, trimmed.
    proc LabelNorm {v} {
        string trim [regsub -all {\s+} [regsub -all {[\x00-\x1f\x7f]} $v " "] " "]
    }

    # One <chat/> of a list read: what of it is within bounds.
    proc ReadStyle {chatNode} {
        set style {}
        set w [xsearch $chatNode -get @wallpaper]
        if {$w in {pattern plain image none}} { dict set style wallpaper $w }
        set a [xsearch $chatNode -get @accent]
        if {$a ne "" && ![catch {NormAccent $a} a]} { dict set style accent $a }
        foreach k {dim blur} {
            set v [xsearch $chatNode -get @$k]
            if {$v ne "" && [UnitOk $v]} { dict set style $k $v }
        }
        set v [string tolower [xsearch $chatNode -get @color]]
        if {[regexp {^#([0-9a-f]{3}|[0-9a-f]{6})$} $v]} { dict set style color $v }
        set v [LabelNorm [xsearch $chatNode -get @label]]
        if {$v ne "" && [string length $v] <= $MAX_LABEL} { dict set style label $v }
        if {[xsearch $chatNode -get @publish] in {1 true}} { dict set style publish 1 }
        set v [xsearch $chatNode -get @look]
        if {$v in {theirs default own}} { dict set style look $v }
        set imgs [xsearch $chatNode image]
        if {[llength $imgs]} {
            set img [ReadImage [lindex $imgs 0]]
            if {$img ne ""} { dict set style image $img }
        }
        return $style
    }

    # An <image/> read: an aesgcm:// url (the key in it), one of the three
    # types, a size within the picture's bound, a sha-256 hash; "" for one
    # that is not.
    proc ReadImage {imgNode} {
        set url [xsearch $imgNode -get @url]
        set type [xsearch $imgNode -get @type]
        set size [xsearch $imgNode -get @size]
        set hash [xsearch $imgNode -get @hash]
        if {[string length $url] > 1024 || [catch {aesgcm_parse $url} parsed] || $parsed eq ""} { return "" }
        if {![dict exists $IMAGE_TYPES $type]} { return "" }
        if {![string is entier -strict $size] || $size <= 0 || $size > $MAX_IMAGE} { return "" }
        if {[HashB64 $hash] eq ""} { return "" }
        set img [dict create url $url type $type size $size width 0 height 0 hash $hash]
        foreach k {width height} {
            set v [xsearch $imgNode -get @$k]
            if {[string is entier -strict $v] && $v >= 0 && $v < 1000000} { dict set img $k $v }
        }
        return $img
    }

    # The base64 sha-256 of a `sha-256:BASE64` hash, "" for any other.
    proc HashB64 {hash} {
        if {[string length $hash] > 64 || ![string match sha-256:* $hash]} { return "" }
        set b64 [string range $hash 8 end]
        if {[catch {binary decode base64 -strict $b64} raw] || [string length $raw] != 32} { return "" }
        return $b64
    }

    # -- the picture: up ---------------------------------------------------

    # The picture of $jid's style to the personal storage, encrypted with a
    # fresh key (file upload -encrypt 1 -personal 1). Without a storage
    # service it stays on this device: "no personal storage".
    method StartImage {jid info path cmd ecb} {
        set n [incr ImageSerial]
        dict set ImageJobs $jid $n
        $client file DiscoverService [mymethod OnImageService $jid $n $info $path $cmd $ecb]
    }

    method Current {jid n} {
        expr {[dict getdef $ImageJobs $jid ""] eq $n}
    }

    method OnImageService {jid n info path cmd ecb args} {
        if {![$self Current $jid $n]} {
            $self ImageFailed $jid $n $ecb "replaced by a later change"
            return
        }
        if {[dict get [$client file services] storage] eq ""} {
            $self ImageFailed $jid $n $ecb "no personal storage"
            return
        }
        $client file upload -id chatstyle-$n -path $path \
            -name wallpaper.[dict get $info ext] -encrypt 1 -personal 1 \
            -command [mymethod OnImageUp $jid $n $info $cmd $ecb] \
            -onerror [mymethod OnPersonalFailed $jid $n $info $path $cmd $ecb]
    }

    # The storage service gave no slot or took no PUT: the upload service,
    # and the copy kept into the storage (file keep), when there is one.
    method OnPersonalFailed {jid n info path cmd ecb why} {
        if {![$self Current $jid $n]} {
            $self ImageFailed $jid $n $ecb "replaced by a later change"
            return
        }
        if {[dict get [$client file services] upload] eq ""} {
            $self ImageFailed $jid $n $ecb $why
            return
        }
        jlog inform "chatsync: a chat style's picture did not go to the personal storage ([log_redact $why]); through the upload service and keep"
        $client file upload -id chatstyle-$n-t -path $path \
            -name wallpaper.[dict get $info ext] -encrypt 1 -personal 0 \
            -command [mymethod OnTransientUp $jid $n $info $cmd $ecb] \
            -onerror [mymethod ImageFailed $jid $n $ecb]
    }

    method OnTransientUp {jid n info cmd ecb url} {
        if {$url eq ""} {
            $self ImageFailed $jid $n $ecb "upload failed"
            return
        }
        $client file keep -url $url \
            -command [mymethod OnImageUp $jid $n $info $cmd $ecb] \
            -onerror [mymethod ImageFailed $jid $n $ecb]
    }

    # The picture is on the storage: its reference goes on the style, which
    # is published, and the chat's style answered.
    method OnImageUp {jid n info cmd ecb url} {
        if {![$self Current $jid $n]} {
            $self ImageFailed $jid $n $ecb "replaced by a later change"
            return
        }
        if {[catch {aesgcm_parse $url} parsed] || $parsed eq ""} {
            $self ImageFailed $jid $n $ecb "the storage answered no encrypted url"
            return
        }
        dict unset ImageJobs $jid
        set style [dict getdef $Styles $jid {}]
        dict set style wallpaper image
        dict set style image [dict create url $url type [dict get $info type] \
            size [dict get $info size] width [dict get $info width] \
            height [dict get $info height] hash [dict get $info hash]]
        set new $Styles
        dict set new $jid $style
        if {[catch {$self CheckBounds $new $jid} why]} {
            $self ImageFailed $jid $n $ecb $why
            return
        }
        $self SetStyles $new [list $jid]
        $self FetchImage [dict get $style image]
        Reply $cmd [$self Style -jid $jid]
    }

    # The picture did not go up (said once, in words, to the caller); the
    # rest of the style stands.
    method ImageFailed {jid n ecb why} {
        if {[$self Current $jid $n]} { dict unset ImageJobs $jid }
        jlog inform "chatsync: a chat style's picture stays on this device: [log_redact $why]"
        if {$ecb ne ""} { {*}$ecb $why }
    }

    # -- the picture: down -------------------------------------------------

    # Every picture a style names that is not in the file store yet.
    method FetchMissing {} {
        set FetchToken ""
        dict for {jid style} $Styles {
            if {[dict exists $style image]} { $self FetchImage [dict get $style image] }
        }
    }

    # A picture fetched once into the file store (keyed by its url), its
    # plaintext checked against the style's hash and its GCM tag; only
    # from a host of the storage service's domain, the upload service's
    # or the account's (file KeepHostOk, storage-0.md §6), else ignored
    # and logged once.
    method FetchImage {img} {
        set url [dict get $img url]
        if {[dict exists $Fetching $url] || [dict exists $Refused $url]} return
        if {![catch {$client file describe -url $url} d] && [dict get $d downloaded]} return
        dict set Fetching $url 1
        if {[catch {$client file DiscoverService [mymethod OnFetchService $img]} why]} {
            dict unset Fetching $url
            jlog inform "chatsync: a chat style's picture was not fetched: [log_redact $why]"
        }
    }

    method OnFetchService {img args} {
        set url [dict get $img url]
        if {![$client file KeepHostOk [attachment_url_host $url]]} {
            dict unset Fetching $url
            dict set Refused $url 1
            jlog warn "chatsync: a chat style's picture on a host not the account's was ignored: [log_url $url]"
            $self Told $url
            return
        }
        set own [jid bare [$client cget -jid]]
        $client file ExpectHashes -url $url -from $own \
            -hashes [list [list sha-256 [HashB64 [dict get $img hash]]]]
        $client file download -url $url -from $own \
            -command [mymethod OnFetched $url] -onerror [mymethod OnFetchFailed $url]
    }

    method OnFetched {url path} {
        dict unset Fetching $url
        $self Told $url
    }

    method OnFetchFailed {url why} {
        dict unset Fetching $url
        jlog inform "chatsync: a chat style's picture was not fetched: [log_redact $why]"
    }

    # What the host sees of the styles naming $url moved: their rows and
    # the list said again.
    method Told {url} {
        dict for {jid style} $Styles {
            if {[dict exists $style image] && [dict get $style image url] eq $url} {
                $self EmitRow $jid
            }
        }
        $client emit chats <ChatStyles> -styles [$self StylesView]
    }

    # -- drafts ----------------------------------------------------------

    tackymethod Draft {args} {
        array set opts {-text ""}
        array set opts $args
        set jid $opts(-jid)
        if {$opts(-text) eq ""} {
            $self ClearDraft $jid 1
            return
        }
        if {[dict exists $Drafts $jid]
                && [dict get $Drafts $jid text] eq $opts(-text)} return
        set ts [tacky::clock microseconds]
        if {[dict exists $Cleared $jid]} {
            dict unset Cleared $jid
            $self SaveCleared $jid
        }
        dict set Drafts $jid [dict create ts $ts text $opts(-text)]
        $self SaveDraft $jid
        $client emit chats <Draft> -jid $jid -text $opts(-text) -ts $ts
        if {[$self Secret $jid]} return
        $self PublishDraft $jid $ts $opts(-text)
    }

    # Sealed to our own devices, or not published at all: never in clear.
    # The plaintext is the draft as the first clients wrote it in clear,
    # <draft xmlns='https://ns.another.im/drafts/0' ts usec><body/></draft>.
    #
    # The text goes as a body sent does (message.tcl XmlText): the
    # characters XML 1.0 cannot carry (a pasted U+0001) are left out of the
    # published copy, the draft kept here as typed; the write refused for
    # anything else is logged, not raised.
    method PublishDraft {jid ts text} {
        if {[catch {::tacky::core::xml::write [j draft -ns $NS_DRAFT \
                -ts [EpochToRfc3339 [expr {$ts / 1000000}]] -usec [expr {$ts % 1000000}] {
                    j body -body [XmlText $text]
                }]} xml]} {
            jlog warn "chatsync: the draft of $jid not published: $xml"
            return
        }
        set sealed [$client pte_seal sealFor drafts $NS_DRAFT $jid $ts $xml]
        if {$sealed eq ""} return
        $client pubsub publishPrivate $NS_DRAFT [j item -id $jid { j #as-is $sealed }] \
            [::xmpp::client::pte_seal::privateOptions max] [mymethod OnPublishResult "draft $jid"]
    }

    tackymethod Drafts {args} {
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
            dict set Cleared $jid [tacky::clock microseconds]
            $self SaveCleared $jid
        }
        $self SaveDraft $jid
        $client emit chats <Draft> -jid $jid -text "" -ts 0
        if {!$retract} return
        $self RetractDraft $jid
    }

    method RetractDraft {jid} {
        if {[$self Secret $jid]} return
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
            # The node emptied or gone, which the server can say unsigned:
            # nothing on the server, but what was typed here stays; a signed,
            # newer draft or clear of
            # another device replaces it as ever.
            set DraftQueue {}
            return
        }
        set gather [$self Gathering]
        xsearch $eventNode items item -script itemNode {
            if {$gather} {
                dict set DraftQueue [xsearch $itemNode -get @id] [list item $itemNode]
                continue
            }
            $self ApplyDraftItem $itemNode
        }
        xsearch $eventNode items retract -script retractNode {
            set jid [xsearch $retractNode -get @id]
            if {$jid eq ""} continue
            if {$gather} {
                dict set DraftQueue $jid [list retract]
                continue
            }
            $self ClearDraft $jid 0
        }
    }

    # Whether a burst of inbound stanzas is open (tacky_store hold): its
    # drafts wait for it to settle.
    method Gathering {} {
        expr {![catch {[$client store] holding} h] && $h}
    }

    # The burst is about to commit (client.tcl Durable): its drafts, the
    # last of each chat, go in with it.
    method OnSettling {args} {
        set queue $DraftQueue
        set DraftQueue {}
        dict for {jid entry} $queue {
            if {[lindex $entry 0] eq "item"} {
                $self ApplyDraftItem [lindex $entry 1]
            } else {
                $self ClearDraft $jid 0
            }
        }
        set resealed $Resealed
        set Resealed {}
        dict for {jid ts} $resealed { $self ResealDraft sealed $jid $ts }
    }

    # pte_seal's word with the owner of the drafts node when it seals the
    # node's items again for a new own device (resealable's current): only
    # the chat's current draft here goes up again, under its own stamp.
    #
    # check: the item at $ts is sealed again when it is the draft this
    # device holds for the chat (one newer than ours that opens is applied
    # first, under ApplyDraftItem's rules). A draft cleared here since, or
    # one emptied, is not: it never comes back for the new device. A newer
    # one here goes up in its place, sealed to every device of ours now.
    #
    # sealed: the copy is up. A change that crossed it (a newer draft of
    # another device, which the copy went over on the server; a clear here
    # or elsewhere, which it undid) is put right: the newer draft up again,
    # or the item retracted again. A burst still settling may hold that
    # change, so the look waits for it.
    method ResealDraft {verb jid ts args} {
        if {![IsChatJid $jid] || [$self Secret $jid]} { return 0 }
        switch -- $verb {
            check {
                if {[dict exists $Cleared $jid] && [dict get $Cleared $jid] >= $ts} { return 0 }
                if {![dict exists $Drafts $jid] || [dict get $Drafts $jid ts] < $ts} {
                    $self ApplyDraftItem [lindex $args 1]
                }
                if {![dict exists $Drafts $jid]} { return 0 }
                set d [dict get $Drafts $jid]
                if {[dict get $d ts] == $ts} { return 1 }
                if {[dict get $d ts] > $ts} {
                    $self PublishDraft $jid [dict get $d ts] [dict get $d text]
                }
                return 0
            }
            sealed {
                if {[dict exists $DraftQueue $jid]} {
                    dict set Resealed $jid $ts
                    return
                }
                if {![dict exists $Drafts $jid]} {
                    jlog debug "chatsync: draft for $jid was cleared while it was sealed again; retracted again"
                    $self RetractDraft $jid
                    return
                }
                set d [dict get $Drafts $jid]
                if {[dict get $d ts] > $ts} {
                    jlog debug "chatsync: draft for $jid changed while it was sealed again; the newer one goes up again"
                    $self PublishDraft $jid [dict get $d ts] [dict get $d text]
                }
            }
        }
    }

    # A remote draft wins when it is newer than the local one (last writer
    # wins across devices, docs/protocol/drafts-0.md), once it proves to be
    # one of our own devices' and opens here (pte_seal openSealed). Nothing
    # is read in clear: the plaintext item older clients wrote is ignored.
    method ApplyDraftItem {itemNode} {
        set jid [xsearch $itemNode -get @id]
        if {![IsChatJid $jid]} {
            # Another node's seal (a synced list's, pte_seal.tcl) planted under
            # its context: said without the id, which the server chose.
            if {[IsNamespace $jid]} {
                jlog inform "chatsync: a draft item under a namespace id was refused: not a chat"
            }
            return
        }
        # The PTE envelope, else the sealed <draft/> of https://ns.another.im/drafts/1
        # (docs/protocol/drafts-1.md: still opened, though no release wrote
        # that name): the context is {node chat} for the one, the chat for
        # the other.
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc ne ""} {
            if {[catch {$client pte_seal pteEnvelope $enc} draftNode]} {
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
        set ts [::xmpp::client::pte_seal::stampOf $draftNode]
        # Ours when not older: an equal stamp is our own publish coming back.
        # Every drop is logged, as the list path's are.
        if {[dict exists $Drafts $jid] && [dict get $Drafts $jid ts] >= $ts} {
            if {$ts < [dict get $Drafts $jid ts]} {
                jlog debug "chatsync: draft for $jid on the server is older than the one here (stamp $ts), not applied"
            } else {
                jlog debug "chatsync: draft for $jid on the server is the one here (stamp $ts), not applied again"
            }
            return
        }
        # Not newer than our own clear: the echo of a draft we have since
        # sent or emptied, still on its way when the clear went out.
        if {[dict exists $Cleared $jid] && [dict get $Cleared $jid] >= $ts} {
            jlog debug "chatsync: draft for $jid on the server is not newer than its clear here (stamp $ts), not applied"
            return
        }
        if {[catch {$client pte_seal openSealed $context $ts $draftNode} text opts]} {
            # One of pte_seal's fixed reasons, never the text.
            if {[lindex [dict get $opts -errorcode] 1] eq "REFUSED"} {
                # Not signed by a device of ours that OMEMO trusts: whoever
                # can write the node (the server, holding every seal key)
                # may have sealed it to us.
                jlog inform "chatsync: draft for $jid refused: $text"
            } else {
                # No identity here, not sealed to this device (it joined
                # later, or its key was not trusted yet; read again when our
                # devices change), or altered: the draft stays as it is.
                jlog debug "chatsync: draft for $jid not readable here: $text"
                set DraftsUnread 1
                dict set KeptDrafts $jid $itemNode
                if {![$client pte_seal sealedToMe $draftNode]} { $self ScheduleRefetch }
            }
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

    # A chat's JID as the chat list keys it: a contact or a room PM (a JID),
    # or a room (its JID with ?join). Never a urn: (a domain may hold ':'),
    # the context other nodes seal under in a chat's place (pte_seal
    # sealFor). The pinned chats and the OMEMO chat choices (chatlist.tcl,
    # omemo.tcl) read their lists' entries by it too.
    # -- secret chats (otr.tcl, mtproto.tcl) ---------------------------------
    #
    # A secret chat's draft, mute and pinned messages are this device's
    # alone: kept and applied here like any chat's, never published, and
    # kept through another device's list, which never names one.

    method Secret {jid} {
        expr {[$client privateChat $jid] ne ""}
    }

    # `otr forget`, `mtproto forget`: the chat's draft, mute, pinned messages
    # and style go with it.
    method forgetChat {jid} {
        if {[dict exists $Drafts $jid]} {
            dict unset Drafts $jid
            $self SaveDraft $jid
        }
        if {[dict exists $Cleared $jid]} {
            dict unset Cleared $jid
            $self SaveCleared $jid
        }
        if {[dict exists $Mutes $jid]} {
            dict unset Mutes $jid
            $self SaveMutes
        }
        if {[dict exists $Pins $jid]} {
            dict unset Pins $jid
            $client setting set -key $PINS_KEY -value $Pins
        }
        if {[dict exists $Styles $jid]} {
            dict unset Styles $jid
            $client setting set -key $STYLES_KEY -value $Styles
        }
        catch {$client message messagestore setNotifyPolicy $jid 0 1}
        if {[$client has chats]} { catch {$client chats ForgetShared $jid} }
    }

    proc IsRoomKey {jid} {
        regexp {\?join$} $jid
    }

    # A room (room@service?join) or a room's private chat (room@service/nick).
    proc IsRoomJid {id} {
        expr {[string match {*\?join} $id] || [string first / $id] >= 0}
    }

    proc IsChatJid {id} {
        regsub {\?join$} $id {} bare
        expr {$bare ne "" && ![IsNamespace $bare] && [jid valid $bare]}
    }

    # A node namespace in an item id's place (urn:xmpp:*, ours under
    # https://ns.another.im/): never a chat.
    proc IsNamespace {id} {
        expr {[string match -nocase urn:* $id] || [string match -nocase https://* $id]}
    }

    proc AsBool {value} {
        return [expr {$value in {1 true yes on}}]
    }
}
