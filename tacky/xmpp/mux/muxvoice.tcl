if 0 {
    tacky_muxvoice - the voice channels of a MUX service, the client side
    (https://ns.another.im/mux/voice/0; the wire is the MUX service's
    docs/protocol/mux-voice-0.md, the MUX design section 7), since 1.3.0-rc1 (as muc2voice in 1.3.0-beta6). (rename-mux:keep)

    A voice channel is a JID of its own on a MUX service, its disco#info a
    conference/audio-video identity with the feature
    https://ns.another.im/mux/voice/0 and the form #info (voice#room,
    voice#transport livekit, voice#participants, voice#max, voice#video,
    voice#screen, voice#stage, voice#e2ee). Its call is a group call to the
    host: groupcall's verbs on the channel's JID come here (groupcall.tcl
    Route -> Handles), and the call is held on a LiveKit SFU the component
    names with the token:

      join     <join/> to the channel -> <join url token identity room
               expires e2ee/>; the SFU half is livekit.tcl's engine,
               expanded here (one WebSocket, two pcs, publisher and
               subscriber, camera and screen share, the speakers) over the
               native tacky::livekit alone, so a build without MatrixRTC
               has voice channels; the token's identity (our occupant id)
               is our key in the call
      members  the channel's occupancy node (NS#participants on the
               channel's JID, published by the component alone, item id =
               occupant id), subscribed and read on watch, on a join and
               after every <Ready>; its notifications are taken from the
               channel's bare JID alone (the pubsub module's kind
               muxvoice). They are the subscription gate: a participant at
               the SFU whose identity is no item is neither subscribed nor
               played (livekit.tcl OnParticipants, OnTrack)
      state    <state/> with <self-mute/>, <self-deaf/>, <hand/>: the whole
               of what we say of ourselves, at the join and on set_mute,
               set_deafen and set_hand
      leave    LiveKit's leave and a courtesy <leave/>
      moderate <moderate occupant-id/> with one action, for a moderator
      moved    a <moved to by/> headline from the channel of our call (to
               our bare JID): out of it, and into the channel named when it
               is of the same room
      invite   XEP-0482 <invite/> with a <voice channel/> child (message.tcl
               ParseCallInvite makes it a call row naming the channel)

    The channel's chat (since 1.3.0-rc9, mux-voice-0 §12): a channel whose
    #info form says voice#chat 1 (`chat` of muxvoice channel) is a room too
    at its own JID: `muc join` of it joins the chat, in the call or not,
    and it is an OMEMO channel as the room's text channels (mux
    IsOmemoChannel: no switch, never a send in the clear). Nothing here
    joins it: the chat and the call are independent, the host opens the
    chat when it shows it. groupcall's verbs on the JID stay the call's
    (Handles), whatever the room's own state.

    Frame E2EE: a channel whose voice#e2ee is `pairwise` (since 1.3.0-rc7,
    mux-voice-0 §9.1) runs LiveKit's frame cryptor (tacky::livekit's, as
    MatrixRTC's calls), our key 0 out before we publish, a new one every
    ROTATE_MS (NewKey, SendKey, OnFrameKey, VoiceKeys), its keys sent to
    each participant alone: an X25519 key pair of ours per
    call, its public half in our <join/> (<key pub/>) and so in our
    occupancy item, where we read everyone else's; each frame key of ours
    sealed per participant (AES-256-GCM under HKDF-SHA256 of the X25519
    secret, the channel, both public keys and the direction bound:
    ::tacky::muxvoice::wrap / unwrap) and sent as <keys index><key
    to/></keys> to the channel, which relays each <key/> to its
    participant stamped with our occupant id (SendPairwise, OnKeys); a
    newcomer, or one whose public key changed, gets our current key, a
    participant gone makes a new one (PairwiseSync, from Moved). The
    service never holds a key. The call's code (`keys` sas on <State>) is
    the seven SAS emoji over every participant's public key, ours
    included: the same for everyone in the call unless someone's key was
    swapped on the way.

    A channel whose voice#e2ee is `megolm` (since 1.3.0-rc8, a Megolm
    channel's call, mux-voice-0 §9.2 and libtacky's
    docs/protocol/megolm-0.md §9) is a MatrixRTC session: the same cryptor,
    driven by the key policy MatrixRTC's calls run (livekit.tcl
    PolicyOpen, PolicyMembers, RunKeyActions over tacky-livekit's keys.rs),
    each frame key of ours sent as io.element.call.encryption_keys inside
    Olm to every other participant's device (matrix SendCallKey: a
    <to-device/> between the accounts, nothing through the channel). Who
    those devices are is the occupancy's: each item names the full JID in
    the call (<participant jid/>), which `matrix ResolveDevice` maps to its
    user's published device; a full JID that is no device of its user, or a
    blocked device, gets no key and none is taken from it. A participant's
    device known or gone, a new device for one, a block: the policy is told
    (a new key after its grace for one gone). A key of theirs comes from the
    matrix module as OnCallKey, taken only from the device the occupancy
    names for its sender. One that comes before the occupancy names its
    device (a newcomer's key often beats its item) is held, at most
    MG_HELD_MAX for MG_HELD_MS, and taken only once that very device is
    named and resolved and its identity key is still the one the key came
    under; else it expires unused. The state's keys say mode megolm, each other
    participant's device and its trust (`megolm`), and `authenticated` when
    every one is verified: Olm authenticates each key, there is no code.

    Any other mode (`mls`, a 1.3 beta's: MLS is not in 1.3), or a device
    without Olm (a megolm channel) or a frame hook, is refused with a
    <Warning> (code no-e2ee), as an encrypted
    MatrixRTC call is on a backend without the frame hook: never joined in
    the clear; a <join/> answer naming another mode than the one we asked
    for (none for pairwise: a downgrade) is refused the same way.

    `none`, a channel whose service says its media is not encrypted, is
    refused so too (since 1.5.0), whatever the user allows: no media of
    ours goes in the clear, and an admin turns the encryption on again with
    mux update_channel -voice_e2ee pairwise. A call under way keeps the
    mode it was joined with, whatever the channel says meanwhile; a rejoin
    whose answer says none ends it (no-e2ee).

    The mode is pinned (since 1.3.0-rc7, mux-voice-0 §9): the strongest
    voice#e2ee each channel was seen with (megolm > pairwise > none, from the
    disco#info a join reads) is kept in the account's store (module_state
    muxvoice/pin:<channel>), so a service that later says a weaker mode
    for it is noticed: the join is refused with a <Warning> -code
    e2ee-downgrade -pinned MODE, nothing sent to the channel (one that says
    none: no-e2ee, above). Only `groupcall join -allow_downgrade 1`, the
    user's explicit choice, joins it anyway and pins the weaker mode; a
    stronger one seen later pins that. The pin goes with the channel
    (<ChannelsChanged> -removed) and with the room (our leave of it, its
    destruction).

    The SFU's URL must be wss: and public, unless the
    installation's matrix_rtc_private_focus is 1 (a test rig), as for a
    Matrix call's focus, which also lets a private or loopback host be
    reached over plain ws: (a public ws: never).

    Tacky API (module muxvoice; every method takes -acc):
        muxvoice watch -jid C               -> list<GroupcallVoice>: the
            channel's occupancy, subscribed (kept across sessions) and read;
            groupcall <State> (phase idle) and <Changed> follow it from then on
        muxvoice unwatch -jid C             -> ""
        muxvoice channel -jid C             -> MuxVoiceInfo: its #info form
        muxvoice set_deafen -jid C -enabled B  -> "": nobody's sound reaches
            us (their audio unsubscribed at the SFU), said in <state/>;
            deafened is muted too (since 1.3.0-rc7), the undeafen puts the
            microphone back as it was
        muxvoice set_listen -jid C -occupant_id ID -enabled B  -> "": one
            participant's sound off (B 0) or on again for us alone (since
            1.3.0-rc7, "mute for me"): their audio unsubscribed at the SFU,
            nothing said to anyone; the call's state lists them (listen_off)
        muxvoice set_hand -jid C -raised B  -> "": the hand, said in <state/>;
            a stage channel's alone (since 1.3.0: raised elsewhere is an error,
            which the service would refuse with the whole <state/>)
        muxvoice moderate -jid C -occupant_id ID -action A ?-value B?
            ?-media M? ?-until US? ?-to C2?  -> "" (<moderate/>; A one of
            server_mute, server_deaf, disconnect, ban, move, speaker;
            -value 0 lifts a mute, a deafening, a ban or a speaker)

    groupcall on a voice channel: start and join join (start says
    <Started>), leave, set_video (the camera: LiveKit's camera source, as the
    channel's voice#video and our video permission allow), set_mute,
    set_screen_share (screen_share), status, participants, list, in_call,
    get, invite (a direct XEP-0482 invite with <voice/>), watch_stream
    -occupant_id ID or -nick N (since 1.3.0-beta6: a member's shared screen is watched by choice, as
    Discord's "Watch": its tracks unsubscribed at the SFU until then, while
    microphones and cameras come by themselves; <ScreenShare> still says a
    share started or stopped, <StreamWatch> -nick N -occupant_id ID -watching 1 -stream S once the
    watched screen plays and -watching 0 when the watch ends, and each
    <State> row says `watching`); its events carry
    `-kind muxvoice` and the `-focus` {type livekit url}. Every participant
    row of <State> carries `voice` (GroupcallVoice: the occupancy item's
    flags) and `occupant_id`; the state itself our own `voice` and `e2ee`.

    Events: muxvoice <Moved> -jid C -to C2 -by ID: the component moved us.

    Internal (groupcall.tcl, client.tcl, message.tcl, mux.tcl):
        Handles JID       1 when groupcall's verbs on JID are ours: a channel
                          known as voice (mux ChannelOf, or its disco#info),
                          or one of a room just joined whose channels are
                          not read yet (mux Unlisted)
        Start JoinVerb LeaveVerb SetVideo SetMute SetScreenShare WatchStream
        Status Participants List InCall LiveCount Get Liveness Invite LeaveAll
                          groupcall's verbs on a voice channel (JoinVerb's -allow_downgrade 1
                          joins below the channel's pinned mode)
        PinOf JID         the channel's pinned mode, none for no pin
        livekit.tcl's hooks (Live, SelfKey, PeerJid, JoinE2ee, LeaveSignal,
        StateExtra, ...)
        OnMessage STANZA  1 for a channel's <moved/>, taken
        OnCallKey ROOMID MXID DEVICE CONTENT  an Olm call key (matrix.tcl)
                          for the Megolm room of one of our calls: 1 taken
                          (or dropped as a forgery), 0 none of ours
    What a megolm call asks of the matrix module (megolm-0's device):
        matrix ResolveDevice FULLJID CMD   CMD {mxid M device D trust T} or {}
        matrix RoomIdOf CHANNEL?join       the channel's Megolm room id
        matrix SendCallKey DEVS ROOMID CONTENT CMD   DEVS {mxid device ..};
                                           CMD UNREACHED FAILED
        matrix OwnMxid, matrix OwnDevice   ours
        OutOfRoom ROOM WHY ?CHANNELS?   our calls there left at once: on mux
                          <Left> (our leave, a destroy answered), <RoomChanged>
                          -gone, <ChannelsChanged> -removed (that channel),
                          the room's MUC face putting us out (301, 307, 321)
                          or destroyed
        OnEvent STANZA    the occupancy node's notifications (pubsub kind)
        Learn JID STANZA  a channel's disco#info

    Client-supplied identity is never taken: answers are matched by the iq
    module to the channel asked, notifications come only from a node we
    hold on the channel's bare JID, a <moved/> only from the channel of our
    call (bare), and an item whose occupant-id names another than its item
    id is dropped. No real JID is read from an item but a megolm channel's
    <participant jid/> (the device the keys go to); the rows' `jid` is "".

    The parsers, pure procs over node dicts:
    ::tacky::muxvoice::info QUERY       -> the #info form's dict, "" for none
    ::tacky::muxvoice::participant ITEM -> {occupant_id ID nick N since US
                                            self_mute .. server_mute
                                            server_mute_camera
                                            server_mute_screen .. speaker ..},
                                            "" for none
    ::tacky::muxvoice::answer IQ        -> {url U token T identity I expires US
                                            e2ee E} of a <join/> result
    ::tacky::muxvoice::fulljid ITEM     -> the full JID a megolm channel's item
                                            names, "" for none
    ::tacky::muxvoice::pubkey ITEM      -> the participant's X25519 public key
                                            (32 bytes) from its <key pub/>, ""
    ::tacky::muxvoice::wrap PRIV OURS THEIRS CHANNEL FROM TO INDEX KEY
                                        -> base64 of IV || AES-256-GCM(KEY)
    ::tacky::muxvoice::unwrap PRIV OURS THEIRS CHANNEL FROM TO INDEX B64
                                        -> KEY (error when it does not open)
    ::tacky::muxvoice::code PUBS        -> seven SAS emoji indices over PUBS
}

namespace eval ::tacky {}
# The LiveKit engine's constants for a voice call (livekit.tcl), as
# matrixrtc.tcl's are for a Matrix call.
namespace eval ::tacky::xmpp::client::muxvoice {
    variable WS_TIMEOUT_MS 10000
    variable RESUME_DELAYS_MS {500 1000 2000 4000 7000}
    variable RESUME_BUDGET_MS 30000
    variable TICK_MS 1000
    variable PROTOCOL 17
    variable HOLD_MS 10000
    # A member back in the call starts with a new key (livekit.tcl GoneKeep).
    variable GONE_KEYS_MS 0
    variable HOLD_MAX 32
    variable KEY_WAIT_MS 10000
    variable RESEND_MS 10000
    variable CODECS {video {vp8} audio {opus}}
    # Simulcast (livekit.tcl CameraLayers, since 1.3.0-rc9): the camera's
    # layers on a backend with the capability `simulcast` (1: none), and
    # the top layer's size, the native backends' capture size.
    variable SIMULCAST_LAYERS 2
    variable CAMERA_WIDTH 640
    variable CAMERA_HEIGHT 480
    variable LEVEL_MS 250
    variable SRC_SCREEN 3
    variable SRC_SCREEN_AUDIO 4
    # A participant's shared screen is watched by choice (livekit.tcl
    # WatchStream): yes, as Discord's "Watch" (since 1.3.0-beta6)
    variable SCREEN_OPT_IN 1
    # Frame keys: a new key after this long of publishing, and the delay
    # before our encryptor takes a new key (the others get it first).
    variable ROTATE_MS 3600000
    variable USE_DELAY_MS 1000
    # A Megolm call's keys from a device the call names nobody by yet (its
    # occupancy item, or its device's answer, still to come): how many are
    # held per call and how long (OnCallKey, Resolved, PruneHeld).
    variable MG_HELD_MAX 16
    variable MG_HELD_MS 30000
    # Pairwise frame keys (§9.1): <key/>s per <keys/> IQ; keys whose
    # sender's occupancy item (its public key) has not come yet, how many
    # are held and how long.
    variable KEYS_PER_IQ 50
    variable HELD_KEYS 64
    variable HELD_MS 30000
    # The occupancy read again at most this often when a key comes from
    # someone it does not name (Refetch).
    variable REFETCH_MS 2000
    # A <moved/> that comes this long after the SFU ended our call there
    # (LiveKit's RemoveParticipant can overtake the component's headline)
    # is still followed.
    variable MOVED_GRACE_MS 5000
}
namespace eval ::tacky::muxvoice {
    variable NS https://ns.another.im/mux/voice/0
    variable NODE https://ns.another.im/mux/voice/0#participants
    variable NS_OCC urn:xmpp:occupant-id:0
    variable NS_INFO http://jabber.org/protocol/disco#info
    variable NS_PUBSUB http://jabber.org/protocol/pubsub
    variable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    variable NS_INVITES urn:xmpp:call-invites:0
    variable FLAGS {self-mute self_mute self-deaf self_deaf camera camera screen screen speaker speaker}
}

proc ::tacky::muxvoice::info {query} {
    variable NS
    if {[dict get $query tag] ne "query"} {
        set query [lindex [xsearch $query query -ns $::tacky::muxvoice::NS_INFO] 0]
        if {$query eq ""} { return "" }
    }
    set features [xsearch $query feature -gather @var]
    if {$NS ni $features} { return "" }
    set f [dict getdef [::tacky::mux::forms $query] ${NS}#info {}]
    set one [list apply {{f var def} {
        set v [dict getdef $f $var {}]
        if {[llength $v]} {lindex $v 0} else {string cat $def}
    }} $f]
    set name ""
    foreach i [xsearch $query identity] {
        if {[xsearch $i -get @category] eq "conference"} { set name [xsearch $i -get @name]; break }
    }
    dict create name $name room [{*}$one voice#room ""] \
        transport [{*}$one voice#transport livekit] \
        participants [::tacky::mux::Int [{*}$one voice#participants 0]] \
        max [::tacky::mux::Int [{*}$one voice#max 0]] \
        video [::tacky::mux::Bool [{*}$one voice#video 0]] \
        screen [::tacky::mux::Bool [{*}$one voice#screen 0]] \
        stage [::tacky::mux::Bool [{*}$one voice#stage 0]] \
        chat [::tacky::mux::Bool [{*}$one voice#chat 0]] \
        e2ee [{*}$one voice#e2ee none]
}

proc ::tacky::muxvoice::participant {item} {
    variable NS
    variable NS_OCC
    variable FLAGS
    set id [xsearch $item -get @id]
    if {$id eq "" || [string length $id] > 256} { return "" }
    set p [lindex [xsearch $item participant -ns $NS] 0]
    if {$p eq ""} { return "" }
    set occ [xsearch $p occupant-id -ns $NS_OCC -get @id]
    # The item is the occupant's: an occupant-id naming another is no item.
    if {$occ ne "" && $occ ne $id} { return "" }
    set out [dict create occupant_id $id nick [xsearch $p -get @nick] \
        since [::tacky::mux::stamp [xsearch $p -get @since]]]
    foreach {tag key} $FLAGS {
        dict set out $key [expr {[llength [xsearch $p $tag -ns $NS]] > 0}]
    }
    # A server mute per source: no media the microphone, camera, screen.
    foreach k {server_mute server_mute_camera server_mute_screen} { dict set out $k 0 }
    dict set out server_mute_by ""
    foreach n [xsearch $p server-mute -ns $NS] {
        switch -- [xsearch $n -get @media] {
            "" {
                dict set out server_mute 1
                dict set out server_mute_by [xsearch $n -get @by]
            }
            camera { dict set out server_mute_camera 1 }
            screen { dict set out server_mute_screen 1 }
        }
    }
    set n [lindex [xsearch $p server-deaf -ns $NS] 0]
    dict set out server_deaf [expr {$n ne ""}]
    dict set out server_deaf_by [if {$n ne ""} {xsearch $n -get @by}]
    set h [lindex [xsearch $p hand -ns $NS] 0]
    dict set out hand [expr {$h ne ""}]
    dict set out hand_since [expr {$h eq "" ? 0 : [::tacky::mux::stamp [xsearch $h -get @since]]}]
    return $out
}

proc ::tacky::muxvoice::answer {iq} {
    variable NS
    set n [lindex [xsearch $iq join -ns $NS] 0]
    if {$n eq ""} { return "" }
    set a [dict get $n attrs]
    dict create url [dict getdef $a url ""] token [dict getdef $a token ""] \
        identity [dict getdef $a identity ""] \
        expires [::tacky::mux::stamp [dict getdef $a expires ""]] \
        e2ee [dict getdef $a e2ee none]
}

# A Megolm channel's participant item (mux-voice-0 §9.2): the full JID of
# the device in the call (<participant jid/>), "" for none or one that is
# no full JID.
proc ::tacky::muxvoice::fulljid {item} {
    variable NS
    set p [lindex [xsearch $item participant -ns $NS] 0]
    if {$p eq ""} { return "" }
    set f [xsearch $p -get @jid]
    if {$f eq "" || [string length $f] > 3071 || [catch {jid norm $f} f] || [jid resource $f] eq ""} { return "" }
    return $f
}

# -- pairwise frame keys (mux-voice-0 §9.1, since 1.3.0-rc7) -------------------

# A participant item's X25519 public key: <key pub='BASE64'/> in its
# <participant/>, 32 bytes; "" for none or a malformed one.
proc ::tacky::muxvoice::pubkey {item} {
    variable NS
    set p [lindex [xsearch $item participant -ns $NS] 0]
    if {$p eq ""} { return "" }
    set b [xsearch $p key -ns $NS -get @pub]
    if {$b eq "" || [string length $b] > 64 || [catch {binary decode base64 -strict $b} pub]
            || [string length $pub] != 32} {
        return ""
    }
    return $pub
}

# The key that seals FROM's frame keys to TO in CHANNEL: HKDF-SHA256 over
# the X25519 secret, its info binding the channel and both public keys in
# the direction of the message (the sender's first), so a key sealed one
# way never opens as the other's or another channel's.
proc ::tacky::muxvoice::WrapKey {priv ours theirs channel sending} {
    set secret [::tacky::crypto::x25519 $priv $theirs]
    lassign [expr {$sending ? [list $ours $theirs] : [list $theirs $ours]}] from to
    set info "another.im voice frame key 0\x00[encoding convertto utf-8 $channel]\x00$from$to"
    return [::tacky::crypto::hkdf "" $secret $info 32]
}

proc ::tacky::muxvoice::Aad {channel from to index} {
    encoding convertto utf-8 "$channel\x00$from\x00$to\x00$index"
}

# Our frame KEY at INDEX sealed for TO (occupant id) whose public key is
# THEIRS, FROM our occupant id: base64 of a random 12-byte IV and the
# AES-256-GCM sealing (tag appended), the occupant ids and the index its AAD.
# BINDING (since the OM round, mux-voice-omemo-0 in libtacky's
# docs/protocol): our OMEMO binding (binding_encode) sealed after the key,
# in a channel whose members see each other's JIDs; "" for none.
proc ::tacky::muxvoice::wrap {priv ours theirs channel from to index key {binding ""}} {
    set k [WrapKey $priv $ours $theirs $channel 1]
    set iv [::tacky::crypto::random 12]
    set sealed [::tacky::crypto::aead_seal $k $iv [Aad $channel $from $to $index] $key$binding]
    return [binary encode base64 $iv$sealed]
}

# The frame key FROM (public key THEIRS) sealed to us (TO, public key
# OURS); an error when it does not open or is no 32-byte key.
proc ::tacky::muxvoice::unwrap {priv ours theirs channel from to index b64} {
    lindex [open_key $priv $ours $theirs $channel $from $to $index $b64] 0
}

# unwrap's {KEY BINDING}: BINDING the bytes sealed after the key, "" for
# none (a sender without OMEMO binding, mux-voice-0 §9.1 as before).
proc ::tacky::muxvoice::open_key {priv ours theirs channel from to index b64} {
    if {[catch {binary decode base64 -strict $b64} raw] || [string length $raw] < 12 + 16 + 32} {
        error "a frame key that is no sealed key"
    }
    set k [WrapKey $priv $ours $theirs $channel 0]
    set plain [::tacky::crypto::aead_open $k [string range $raw 0 11] [Aad $channel $from $to $index] \
        [string range $raw 12 end]]
    if {[string length $plain] < 32} { error "a frame key of [string length $plain] bytes" }
    list [string range $plain 0 31] [string range $plain 32 end]
}

# -- the OMEMO binding of a call key (mux-voice-omemo-0, the OM round) ---------

# What an OMEMO identity signs to bind a call's X25519 public key PUB, its
# occupant id OID in CHANNEL, to the device DEV of the bare JID JID.
proc ::tacky::muxvoice::binding_bytes {channel oid pub jid dev} {
    return "[encoding convertto utf-8 "another.im voice omemo 0\x00$channel\x00$oid\x00"]$pub[encoding convertto utf-8 "\x00$jid\x00$dev"]"
}

# The binding sealed after a frame key: version 1, the JID's length (two
# bytes, big-endian) and UTF-8, the device id (four bytes), the 64-byte
# signature.
proc ::tacky::muxvoice::binding_encode {jid dev sig} {
    set j [encoding convertto utf-8 $jid]
    if {[string length $j] > 3071 || [string length $sig] != 64} { error "no binding of $jid" }
    return "\x01[binary format SI [string length $j] $dev]$j$sig"
}

# binding_encode's {jid J device D sig SIG}, "" for none or nonsense.
proc ::tacky::muxvoice::binding_parse {b} {
    if {[string length $b] < 1 + 2 + 4 + 64 || [string index $b 0] ne "\x01"} { return "" }
    if {[binary scan $b @1SuIu n dev] != 2} { return "" }
    if {$n < 3 || [string length $b] != 7 + $n + 64} { return "" }
    if {[catch {encoding convertfrom -profile strict utf-8 [string range $b 7 [expr {6 + $n}]]} jid]
            || [catch {jid norm $jid} norm] || $norm ne $jid || ![jid valid $jid]
            || [jid resource $jid] ne "" || $dev <= 0} {
        return ""
    }
    dict create jid $jid device $dev sig [string range $b end-63 end]
}

# The call's code: the SAS emoji (sas.tcl) over every participant's public
# key, ours included, so everyone in the call sees the same seven.
proc ::tacky::muxvoice::code {pubs} {
    calls_sas {*}[lmap p [lsort -unique $pubs] { binary encode hex $p }]
}

tacky::type tacky_muxvoice {
    option -client -readonly yes
    variable client

    typevariable NS https://ns.another.im/mux/voice/0
    typevariable NODE https://ns.another.im/mux/voice/0#participants
    typevariable NS_INFO http://jabber.org/protocol/disco#info
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_INVITES urn:xmpp:call-invites:0
    typevariable KIND muxvoice
    # How long a channel's disco#info is believed before a join asks again.
    typevariable INFO_TTL_MS 60000
    # The most occupancy items taken from one channel (voice#max is 250 at
    # most).
    typevariable MAX_ITEMS 500

    # The frame encryption modes by strength (the pin, mux-voice-0 §9).
    typevariable RANK {none 0 pairwise 1 megolm 2}

    # Words for a <join/> refused, per condition (and app condition).
    typevariable JoinWords {
        forbidden "We may not join this voice channel"
        not-member "Only the room's members join its voice channels"
        banned "We are banned from this voice channel"
        not-allowed "The voice channel does not allow that"
        channel-full "The voice channel is full"
        item-not-found "No such voice channel"
        service-unavailable "The voice server is unavailable"
        sfu-down "The voice server is unavailable"
        resource-constraint "Too many joins; try again in a minute"
        remote-server-timeout "The voice channel did not answer"
    }
    typevariable ModerateWords {
        forbidden "We may not do that to that member"
        not-allowed "The voice channel does not allow that"
        item-not-found "That member is not in the voice channel"
        not-in-call "That member is not in the voice channel"
        bad-request "The voice channel refused that"
        sfu-down "The voice server did not answer; it will be enforced when it does"
    }

    # 1 when tacky::livekit loaded.
    variable Native 0
    # The engine's (livekit.tcl): chat jid -> session, the last <State>,
    # the flush due.
    variable Sess
    variable Sent
    variable Dirty
    variable Seq 0
    # channel JID -> {info D at MS}: its #info form as last read.
    variable Info {}
    # channel JID -> occupant id -> participant dict (the occupancy node).
    variable Members {}
    # channel JID -> occupant id -> its X25519 public key (its item's
    # <key pub/>, a pairwise channel's), for those whose item has one.
    variable Pubs {}
    # channel JID -> occupant id -> the full JID its item names (a Megolm
    # channel's, mux-voice-0 §9.2).
    variable Jids {}
    # channel JID -> occupant id -> {full F state asking|ok|none dev D}:
    # the device a Megolm call's participant is (matrix ResolveDevice: D
    # {mxid M device D trust T}, none for a full JID that is no published
    # device of its user's: given no key, and none taken from it).
    variable Devs {}
    # channel JID -> 1 while MegolmSync runs (2: asked again meanwhile).
    variable Syncing {}
    # channel JID -> the call keys (at most sixteen: {room mxid device
    # content}) that came from a device no participant has resolved to yet.
    variable HeldKeys {}
    # channel JID -> when its occupancy was last read again (Refetch).
    variable Refetched {}
    # channel JID -> 1: the host unwatched it while we were in its call;
    # the subscription goes when the call ends (DropUnwatched).
    variable Unwatched {}
    # channel JID -> occupant id -> nick, every participant seen there
    # while in its call (a member who left is named on <PeerLeft>).
    variable Seen {}
    # channel JID -> our call before and while the SFU holds it: {state
    # asking|joined video V camera C ours O identity ID muted M deaf D hand H
    # gen N ?muted_before_deaf B?}
    variable Calls {}
    # The joins given up before their answer, gen -> {jid J pub P} (P our
    # public key in the <join/>), and the tokens such joins were given,
    # channel JID -> {OID P} (OID our occupant id), until a <leave/> says
    # that nobody uses them (GiveBack).
    variable GivenUp {}
    variable Given {}
    # channel JID -> {at MS stand S}: our call there that the SFU ended
    # (not our leave), for a <moved/> arriving after it (MOVED_GRACE_MS);
    # S what was on and off in it (Standing).
    variable Ended {}
    # channel JID -> {mode M room R}: the strongest frame encryption the
    # channel was seen with (pairwise; none is no pin), and its room, kept
    # in the account's store (module_state muxvoice/pin:<channel>).
    variable Pins {}
    variable store ""
    variable accountId ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        if {![catch {list [$client store] [$client account_id]} sa]} {
            lassign $sa store accountId
            catch {
                set mapped {}
                foreach {key value} [$store module_prefix $accountId muxvoice pin:] {
                    set v [encoding convertfrom utf-8 $value]
                    if {[catch {dict get $v mode} m]} continue
                    # A 1.3 beta's `mls` pin (MLS is not in 1.3): the
                    # channel's strongest mode now is pairwise, which a
                    # service that drops MLS offers; kept as that, so a
                    # channel in the clear is still a downgrade, and
                    # written back once.
                    if {$m eq "mls"} {
                        set m pairwise
                        dict set v mode pairwise
                        lappend mapped [::tacky::core::storage::op_module_put_text $accountId muxvoice $key $v]
                    }
                    if {![dict exists $RANK $m] || $m eq "none"} continue
                    dict set Pins [string range $key 4 end] [dict create mode $m room [dict getdef $v room ""]]
                }
                if {[llength $mapped]} { $store commit $mapped }
            }
        }
        set Sess [dict create]
        set Sent [dict create]
        set Dirty [dict create]
        set Native [expr {[::tacky::core::build::has livekit] && ![catch {package require tacky::livekit}]}]
        catch {$client pubsub kind $KIND [mymethod OnEvent]}
        $client ask answer pcOf muxvoice [mymethod RemotePc]
        $client ask answer groupWay muxvoice [mymethod AskGroupWay]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Closing> [mymethod OnClosing]
        # Out of the room, or the channel gone: out of its call at once,
        # not when the service's reconciliation drops us (OutOfRoom).
        $client bus subscribe $self mux:<Left> [mymethod OnRoomLeft]
        $client bus subscribe $self mux:<RoomChanged> [mymethod OnRoomChanged]
        $client bus subscribe $self mux:<ChannelsChanged> [mymethod OnChannelsChanged]
        $client bus subscribe $self muc:<Left> [mymethod OnMucLeft]
        $client bus subscribe $self muc:<Destroyed> [mymethod OnMucDestroyed]
        # A Megolm call's devices read again when a user's change.
        $client bus subscribe $self matrix:<KeyChanged> [mymethod OnDevicesChanged]
        $client bus subscribe $self matrix:<NewDevice> [mymethod OnDevicesChanged]
        $client bus subscribe $self matrix:<DeviceTrust> [mymethod OnDevicesChanged]
        $client bus subscribe $self matrix:<Members> [mymethod OnMembers]
        # Our calls' media keys come sealed in Olm (megolm-0 §9).
        if {[$client has matrix]} { catch {$client matrix CallKeys muxvoice [mymethod OnCallKey]} }
    }

    destructor {
        catch {$client ask forget muxvoice}
        catch {$client matrix CallKeys muxvoice ""}
        catch {$client bus unsubscribe $self}
        catch {$client pubsub kind $KIND ""}
        dict for {jid s} $Sess { catch {$self Teardown $jid} }
        cancel_instance_timers $selfns
    }

    # =====================================================================
    # The LiveKit client half (livekit.tcl) and what it asks of us
    # =====================================================================

    livekit_engine ::tacky::xmpp::client::muxvoice

    method Lk {args} { ::tacky::livekit {*}$args }
    method Kind {jid} { return $KIND }
    method LogTag {} { return $KIND }

    proc Bare {jid} {
        regsub {\?join$} $jid {} jid
        return [jid norm [jid bare $jid]]
    }

    proc IdentityOf {m} { dict get $m identity }

    method ChatOf {jid} { return $jid }

    # The members: the occupancy node's items, oldest first, each keyed by
    # its occupant id, its GroupcallVoice and occupant id on its <State> row.
    method Live {jid {now ""}} {
        set rows {}
        dict for {id p} [dict getdef $Members $jid {}] {
            lappend rows [list [dict get $p since] $id $p]
        }
        set out {}
        foreach r [lsort -integer -index 0 $rows] {
            lassign $r since id p
            lappend out $id [dict create user [dict get $p nick] identity $id \
                intent [expr {[dict get $p camera] ? "video" : "audio"}] \
                created [expr {$since / 1000}] live 1 \
                extra [dict create occupant_id $id voice [dict remove $p nick]]]
        }
        return $out
    }

    # Our occupant id: the token's identity, else the room's (mux join).
    method SelfKey {jid} {
        if {[dict exists $Calls $jid] && [dict get $Calls $jid identity] ne ""} {
            return [dict get $Calls $jid identity]
        }
        dict getdef [$self Joined $jid] occupant_id ""
    }
    method SelfIdentity {jid} { $self SelfKey $jid }

    # No real JID is published for a participant.
    method PeerJid {jid m} { return "" }

    method LeftMember {jid key} {
        list [dict getdef [dict getdef $Seen $jid {}] $key $key] $key ""
    }

    method MeNick {jid} {
        set p [dict getdef [dict getdef $Members $jid {}] [$self SelfKey $jid] {}]
        if {$p ne "" && [dict get $p nick] ne ""} { return [dict get $p nick] }
        set n [dict getdef [$self Joined $jid] nick ""]
        if {$n eq ""} { set n [jid username [jid bare [$client cget -jid]]] }
        return $n
    }

    # mux's native join of the channel's room this session, {} for none.
    method Joined {jid} {
        if {[catch {$client mux JoinedRoom [$self RoomOfChannel $jid]} j]} { return {} }
        return $j
    }

    # The frame E2EE at the JoinResponse: our cryptor opened, in a pairwise
    # channel our first key (index 0) set and sent before anything is
    # published, the keys that came before set. A call with no mode (Joinable
    # lets none through) ends here: nothing goes in the clear.
    method JoinE2ee {jid e me} {
        if {[$self ModeOf $jid] eq "none"} {
            $self Fail $jid no-e2ee "no voice goes without media encryption"
            return 0
        }
        set c [$self Lk cryptor new -keyring-size 256 -key-size 128 -ratchet-window 8]
        dict set Sess $jid cryptor $c
        set mode ""
        catch {
            package require tacky::media::e2ee
            set mode [::tacky::media::e2ee::open [$self E2eeId $jid] -self $me \
                -cryptor [list ::tacky::xmpp::client::muxvoice::Cryptor $c $me] \
                -emit [list $client emit calls] \
                -ratchet-window 8 -failure-tolerance 10 -key-ring-size 256]
        }
        if {$mode eq ""} {
            $self Fail $jid no-e2ee "this device's media cannot encrypt this voice channel"
            return 0
        }
        dict set Sess $jid e2ee $mode
        if {$mode ne "transform"} {
            catch {$self Lk cryptor free $c}
            dict set Sess $jid cryptor ""
        }
        foreach {identity index key} [dict getdef [dict get $Sess $jid] pending_keys {}] {
            $self E2ee set_key $jid $identity $index $key
        }
        dict set Sess $jid pending_keys {}
        if {[$self ModeOf $jid] eq "megolm"} {
            # A MatrixRTC session (§9.2): the key policy makes, sends and
            # takes our keys as the devices of the call are known.
            $self PolicyOpen $jid
            $self MegolmSync $jid
            return 1
        }
        $self NewKey $jid 0 1
        return 1
    }

    # A new frame key of ours at INDEX: set, sent, and taken
    # by our encryptor at once (NOW 1: before we publish) or after
    # USE_DELAY_MS (a rotation: the others get it first).
    method NewKey {jid index {now 0}} {
        set key [::tacky::crypto::random 32]
        set index [expr {$index % 256}]
        dict set Sess $jid keys $index $key
        dict set Sess $jid key_last $index
        dict set Sess $jid key_made [tacky::clock milliseconds]
        $self E2ee set_key $jid [$self KeyId $jid] $index $key
        $self SendKey $jid $index
        if {$now} {
            $self UseKey $jid $index
        } else {
            tacky::clock after [V USE_DELAY_MS] [list catch [mymethod UseKey $jid $index $key]]
        }
    }

    # KEY (a delayed use's): taken only while it is still our key at INDEX,
    # so a rotation's timer outliving a rejoin, whose keys start again, is
    # nothing.
    method UseKey {jid index {key ""}} {
        if {![dict exists $Sess $jid]} return
        if {$key ne "" && [dict getdef [dict get $Sess $jid keys] $index ""] ne $key} return
        dict set Sess $jid key_index $index
        $self E2ee use_key $jid [$self KeyId $jid] $index
    }

    # Our key INDEX, sealed to every participant whose key we know (a
    # pairwise channel's).
    method SendKey {jid index} {
        set key [dict getdef [dict get $Sess $jid keys] $index ""]
        if {$key eq ""} return
        if {[$self ModeOf $jid] eq "pairwise"} {
            dict set Sess $jid sent_to {}
            $self SendPairwise $jid $index ""
        }
    }

    # A participant's frame key (OnKeys, opened under its public key): set,
    # or kept until our cryptor is open.
    method OnFrameKey {jid identity index key} {
        if {![dict exists $Sess $jid]} {
            jlog inform "muxvoice: a frame key for $jid, a call we are not in: dropped"
            return
        }
        if {$identity eq [$self SelfIdentity $jid]} {
            # Our own sending ring is filled by us alone.
            jlog inform "muxvoice: a frame key for $jid under our own identity dropped"
            return
        }
        if {[dict get $Sess $jid e2ee] eq ""} {
            dict set Sess $jid pending_keys [list {*}[dict get $Sess $jid pending_keys] $identity $index $key]
        } else {
            $self E2ee set_key $jid $identity $index $key
        }
        dict set Sess $jid got_keys $identity $index
        dict set Sess $jid peer_keys $identity $index $key
        $self Touch $jid
    }

    # Whether our key is out and whose we hold (GroupcallKeys).
    method VoiceKeys {jid} {
        set jid [jid norm $jid]
        if {![dict exists $Sess $jid]} {
            set enc [expr {[$self ModeOf $jid] ne "none"}]
            return [dict create jid $jid state [expr {$enc ? "waiting" : "none"}] index -1 missing {} error ""]
        }
        set s [dict get $Sess $jid]
        set me [$self SelfKey $jid]
        set missing {}
        foreach {k m} [$self Live $jid] {
            if {$k eq $me} continue
            if {![dict exists [dict get $s got_keys] $k]} { lappend missing $k }
        }
        set state [expr {[dict get $s key_index] < 0 ? "waiting"
            : [llength $missing] ? "partial" : "ready"}]
        dict create jid $jid state $state index [dict get $s key_index] missing $missing error ""
    }

    # The frame encryption our call in JID runs: megolm, pairwise (as
    # the channel's disco#info said at the join) or none.
    method ModeOf {jid} {
        if {![dict exists $Calls $jid]} { return none }
        set c [dict get $Calls $jid]
        if {[dict getdef $c megolm 0]} { return megolm }
        if {[dict getdef $c pairwise 0]} { return pairwise }
        return none
    }

    # The keys as <State> gives them (GroupcallKeys): VoiceKeys, and in a
    # pairwise call the code over every participant's public key we hold
    # (ours included) and whose are still unknown.
    method KeysView {jid} {
        set v [dict remove [$self VoiceKeys $jid] jid error]
        dict set v mode [$self ModeOf $jid]
        if {[dict get $v mode] eq "megolm"} {
            # Olm authenticates each key to its device (megolm-0 §9): the
            # call is authenticated when every other participant's device
            # is verified; no code.
            set rows [$self MegolmRows $jid]
            set all [expr {[llength $rows] > 0}]
            foreach r $rows { if {[dict get $r trust] ne "verified"} { set all 0 } }
            dict set v megolm $rows
            dict set v authenticated $all
            return $v
        }
        if {[dict get $v mode] eq "pairwise" && [dict exists $Calls $jid kp]} {
            set me [$self SelfKey $jid]
            set pubs [list [lindex [dict get $Calls $jid kp] 1]]
            set unknown {}
            foreach {k m} [$self Live $jid] {
                if {$k eq $me} continue
                set p [dict getdef [dict getdef $Pubs $jid {}] $k ""]
                if {$p eq ""} { lappend unknown $k } else { lappend pubs $p }
            }
            set sas [::tacky::muxvoice::code $pubs]
            dict set v sas $sas
            dict set v sas_emoji [calls_sas_emoji $sas]
            dict set v sas_names [calls_sas_names $sas]
            dict set v unknown $unknown
            if {[$self BindsOmemo $jid]} {
                set rows {}
                set all 1
                foreach {k m} [$self Live $jid] {
                    if {$k eq $me} continue
                    set b [$self Vouch $jid $k]
                    lappend rows $b
                    if {[dict get $b verify] ne "ok" || [dict get $b trust] ne "trusted"} { set all 0 }
                }
                dict set v omemo $rows
                dict set v authenticated [expr {$all && [llength $rows] > 0}]
            }
        }
        return $v
    }

    # -- the OMEMO binding of our call key (mux-voice-omemo-0) -------------------

    # Whether call keys in JID are bound to OMEMO identities: a channel whose
    # members see each other's JIDs (its disco#info at the join: members only
    # and non-anonymous), and not a guest's call (a guest's identity is the
    # session's own and vouches for nothing: SAS alone, as in the lobby).
    method BindsOmemo {jid} {
        if {![dict getdef [dict getdef $Info $jid {}] private 0]} { return 0 }
        if {![catch {$client anonymous} anon] && $anon} { return 0 }
        expr {![catch {$client has omemo} o] && $o}
    }

    # Our binding for the key pair OURS under occupant id ME in JID (made
    # once a key pair and id: {me pub bytes} in Calls' bind), "" for none.
    method OwnBinding {jid me ours} {
        if {$me eq "" || ![$self BindsOmemo $jid]} { return "" }
        set c [dict getdef [dict get $Calls $jid] bind {}]
        if {$c ne "" && [lindex $c 0] eq $me && [lindex $c 1] eq $ours} { return [lindex $c 2] }
        set blob ""
        catch {
            set mine [$client bare]
            set dev [$client omemo VoiceDevice]
            if {$dev eq ""} { error "no OMEMO device" }
            set signed [$client omemo VoiceSign [::tacky::muxvoice::binding_bytes $jid $me $ours $mine $dev]]
            if {$signed ne ""} {
                set blob [::tacky::muxvoice::binding_encode [dict get $signed jid] \
                    [dict get $signed device] [dict get $signed sig]]
            }
        }
        dict set Calls $jid bind [list $me $ours $blob]
        return $blob
    }

    # A sender's binding, sealed after their key under their public key
    # PUB: kept (Sess bindings), its verdict asked again (Vouch).
    method TakeBinding {jid sender pub blob} {
        if {![dict exists $Sess $jid] || ![$self BindsOmemo $jid]} return
        set b [::tacky::muxvoice::binding_parse $blob]
        if {$blob ne "" && $b eq ""} {
            jlog warn "muxvoice: $jid: $sender's OMEMO binding is malformed: ignored"
        }
        if {$b eq ""} {
            # (`dict unset` fails where no sender had one yet)
            if {[dict exists $Sess $jid bindings $sender]} { dict unset Sess $jid bindings $sender }
            return
        }
        dict set b pub $pub
        dict set Sess $jid bindings $sender $b
    }

    # The real bare JID a channel of the room $room paired with the occupant
    # id $occId (a room's occupant ids are the same in all its channels, the
    # MUX design §3.2): from the presences of its channels OMEMO has pairs
    # of; "" when none did.
    method OccupantJidOf {room occId} {
        if {$occId eq ""} { return "" }
        foreach r [$client omemo OccupantRooms] {
            if {[catch {$client mux RoomOf $r} owner] || $owner ne $room || ![$client omemo KnownChannel $r]} continue
            set j [$client omemo OccupantJid $r $occId]
            if {$j ne ""} { return $j }
        }
        return ""
    }

    # A participant's binding as KeysView gives it (GroupcallKeyBinding):
    # verify none (no binding came: SAS alone vouches for them), or the
    # signature's ok, bad or unknown (the device's key not held yet: its
    # bundles are asked and the state is told again), with the device's
    # trust. A binding over another public key than theirs now is none.
    method Vouch {jid k} {
        set out [dict create occupant_id $k jid "" device 0 verify none trust "" verified 0]
        set b [dict getdef [dict getdef [dict get $Sess $jid] bindings {}] $k {}]
        set pub [dict getdef [dict getdef $Pubs $jid {}] $k ""]
        if {$b eq "" || $pub eq "" || [dict get $b pub] ne $pub} { return $out }
        dict set out jid [dict get $b jid]
        dict set out device [dict get $b device]
        # The binding must name whom the channel says holds that occupant
        # id (its presences' real JID): a trusted member's valid binding put
        # on another's slot (the service's key in Alice's place, signed by a
        # colluding member) is no one's. Unknown: none; another: bad.
        set real ""
        catch {set real [$self OccupantJidOf [$self RoomOfChannel $jid] $k]}
        if {$real eq ""} { return $out }
        if {$real ne [dict get $b jid]} {
            jlog warn "muxvoice: $jid: $k's call key is bound to [dict get $b jid], the channel says $real: not vouched for"
            return [dict set out verify bad]
        }
        set bytes [::tacky::muxvoice::binding_bytes $jid $k $pub [dict get $b jid] [dict get $b device]]
        if {[catch {$client omemo VoiceVouch [dict get $b jid] [dict get $b device] $bytes \
                [dict get $b sig] [mymethod Touch $jid]} r]} {
            return [dict set out verify unknown]
        }
        return [dict merge $out $r]
    }

    # Our key INDEX sealed to each participant whose public key we hold
    # (ONLY: those alone, "" every one), in <keys/> IQs to the channel,
    # KEYS_PER_IQ <key/>s each; whom it went to is kept (sent_to: their
    # key and the index), so PairwiseSync knows who lacks it.
    method SendPairwise {jid index only} {
        if {![dict exists $Sess $jid] || ![dict exists $Calls $jid kp]} return
        set key [dict getdef [dict get $Sess $jid keys] $index ""]
        if {$key eq ""} return
        lassign [dict get $Calls $jid kp] priv ours
        set me [$self SelfKey $jid]
        set pubs [dict getdef $Pubs $jid {}]
        set binding [$self OwnBinding $jid $me $ours]
        set out {}
        foreach {k m} [$self Live $jid] {
            if {$k eq $me || ![dict exists $pubs $k]} continue
            if {$only ne "" && $k ni $only} continue
            set theirs [dict get $pubs $k]
            if {[catch {::tacky::muxvoice::wrap $priv $ours $theirs $jid $me $k $index $key $binding} w]} {
                jlog warn "muxvoice: $jid: our frame key $index not sealed to $k: $w"
                continue
            }
            lappend out [list $k $theirs] $w
        }
        # With the stream down nothing goes, and nothing is marked sent:
        # the next PairwiseSync (OnReady's Fetch) seals it again.
        if {![llength $out] || ![$client iq IsLive]} return
        set sealed {}
        foreach {kt w} $out {
            lassign $kt k theirs
            dict set Sess $jid sent_to $k [list $theirs $index]
            lappend sealed $k $w
        }
        set out $sealed
        set n [V KEYS_PER_IQ]
        for {set i 0} {$i < [llength $out]} {incr i [expr {2 * $n}]} {
            set part [lrange $out $i [expr {$i + 2 * $n - 1}]]
            $client iq request -type set -to $jid -payload [j keys -ns $NS -index $index {
                foreach {k w} $part { j key -to $k -body $w }
            }] -command [mymethod OnKeysSent $jid $index [dict keys $part]]
        }
    }

    # A <keys/> refused: those it named lack our key; they are sealed to
    # again on the next change of the members (or of our key).
    method OnKeysSent {jid index ks stanza} {
        if {[xsearch $stanza -get @type] eq "result" || ![dict exists $Sess $jid]} return
        jlog warn "muxvoice: $jid: our frame key $index was refused: [stanza_error_text $stanza]"
        foreach k $ks {
            if {[lindex [dict getdef [dict get $Sess $jid sent_to] $k {}] 1] == $index} {
                dict unset Sess $jid sent_to $k
            }
        }
    }

    # The members changed in a pairwise call: one we had given our key to
    # gone, a new key of ours (index + 1, sent to everyone left); else our
    # current key to everyone new or whose public key changed (a new
    # device of theirs, whose own keys start again); and keys held for a
    # sender whose public key had not come yet opened.
    method PairwiseSync {jid} {
        if {![dict exists $Sess $jid] || [$self ModeOf $jid] ne "pairwise"} return
        set s [dict get $Sess $jid]
        if {[dict get $s e2ee] in {"" none}} return
        set last [dict getdef $s key_last -1]
        if {$last < 0} return
        set me [$self SelfKey $jid]
        set live [dict keys [dict create {*}[$self Live $jid]]]
        set pubs [dict getdef $Pubs $jid {}]
        set gone 0
        dict for {k v} [dict getdef $s sent_to {}] {
            if {$k ni $live} {
                set gone 1
                dict unset Sess $jid sent_to $k
            } elseif {[dict exists $pubs $k] && [lindex $v 0] ne [dict get $pubs $k]} {
                # Their new key pair: what they sent under the old is void.
                dict unset Sess $jid got_keys $k
                dict unset Sess $jid peer_keys $k
            }
        }
        $self HeldKeys $jid
        if {$gone} {
            $self NewKey $jid [expr {$last + 1}]
            return
        }
        set due {}
        foreach k $live {
            if {$k eq $me || ![dict exists $pubs $k]} continue
            if {[dict getdef [dict get $Sess $jid sent_to] $k {}] ne [list [dict get $pubs $k] $last]} {
                lappend due $k
            }
        }
        if {[llength $due]} { $self SendPairwise $jid $last $due }
    }

    # A <keys/> the channel relayed (§9.1): from the channel of our
    # pairwise call (its bare JID alone), naming its sender's occupant id
    # and holding the <key/> sealed to us. Opened with the sender's public
    # key from its occupancy item; one whose item has not come yet is
    # held (HELD_KEYS at most, HELD_MS long) until it does.
    method OnKeys {stanza ks} {
        set from [xsearch $stanza -get @from]
        if {$from eq "" || [catch {jid norm $from} from] || [jid resource $from] ne ""} return
        if {![dict exists $Sess $from] || [$self ModeOf $from] ne "pairwise"} {
            jlog inform "muxvoice: frame keys from $from, no pairwise call of ours: dropped"
            return
        }
        set sender [xsearch $ks -get @from]
        set index [xsearch $ks -get @index]
        set me [$self SelfKey $from]
        if {$sender eq "" || [string length $sender] > 256 || $sender eq $me
                || ![::tacky::xmpp::isint $index] || $index < 0 || $index > 255} {
            jlog inform "muxvoice: $from: a malformed frame key: dropped"
            return
        }
        set k ""
        foreach n [xsearch $ks key] {
            if {[xsearch $n -get @to] in [list $me ""]} { set k $n; break }
        }
        if {$k eq ""} return
        set held [dict getdef [dict get $Sess $from] held_keys {}]
        lappend held [list [tacky::clock milliseconds] $sender $index [xsearch $k -get body] ""]
        dict set Sess $from held_keys [lrange $held end-[expr {[V HELD_KEYS] - 1}] end]
        $self HeldKeys $from
        # A key from someone the occupancy has not named: their item's
        # event is late or lost (a server's CSI queue keeps only the newest
        # event of a node), so the node is read again.
        if {![dict exists [dict getdef $Pubs $from {}] $sender]} { $self Refetch $from }
    }

    # The occupancy of JID read again (OnItems), at most once in
    # REFETCH_MS: a participant's key came before anything named them.
    # The service lists a newcomer only once the SFU has it, often after
    # its key came: read again every REFETCH_MS while a key held for
    # someone unnamed is still fresh (HELD_MS).
    method Refetch {jid} {
        set now [tacky::clock milliseconds]
        if {$now - [dict getdef $Refetched $jid -[V REFETCH_MS]] < [V REFETCH_MS]} return
        dict set Refetched $jid $now
        if {[$client iq IsLive]} { $self Fetch $jid }
        tacky::clock after [V REFETCH_MS] [list catch [mymethod RefetchHeld $jid]]
    }

    method RefetchHeld {jid} {
        if {![dict exists $Sess $jid]} return
        set now [tacky::clock milliseconds]
        set pubs [dict getdef $Pubs $jid {}]
        foreach h [dict getdef [dict get $Sess $jid] held_keys {}] {
            if {$now - [lindex $h 0] < [V HELD_MS] && ![dict exists $pubs [lindex $h 1]]} {
                $self Refetch $jid
                return
            }
        }
        if {[dict exists $HeldKeys $jid]} { $self Refetch $jid }
    }

    # Every held key whose sender's public key we hold now, opened; one
    # that does not open under it is held on (a rejoin's new key can come
    # before the item saying the new public key) and tried again under the
    # next public key; those older than HELD_MS dropped.
    method HeldKeys {jid} {
        if {![dict exists $Sess $jid] || ![dict exists $Calls $jid kp]} return
        lassign [dict get $Calls $jid kp] priv ours
        set me [$self SelfKey $jid]
        set now [tacky::clock milliseconds]
        set pubs [dict getdef $Pubs $jid {}]
        set keep {}
        foreach h [dict getdef [dict get $Sess $jid] held_keys {}] {
            lassign $h at sender index b64 tried
            set fresh [expr {$now - $at < [V HELD_MS]}]
            set pub [dict getdef $pubs $sender ""]
            if {$pub eq "" || $pub eq $tried} {
                if {$fresh} { lappend keep $h }
                continue
            }
            if {[catch {::tacky::muxvoice::open_key $priv $ours $pub $jid $sender $me $index $b64} opened]} {
                jlog inform "muxvoice: $jid: a frame key from $sender did not open: $opened"
                if {$fresh} { lappend keep [lreplace $h 4 4 $pub] }
                continue
            }
            lassign $opened key binding
            $self TakeBinding $jid $sender $pub $binding
            $self OnFrameKey $jid $sender $index $key
        }
        if {[dict exists $Sess $jid]} { dict set Sess $jid held_keys $keep }
    }

    # -- a Megolm channel's call: a MatrixRTC session (mux-voice-0 §9.2) ----------
    #
    # Each participant's item names its full JID; the matrix module maps it
    # to the user's published device (megolm-0 §1.2's strong rule: a full
    # JID whose device id is not that device's gets no key), and the key
    # policy (livekit.tcl PolicyMembers) is told the participants whose
    # device is known and may have our key (matrix CallKeyGoes), as
    # "occupant|mxid|device", so a participant's new device is a leave and a
    # join to it (a new key).
    # Its sends go through `matrix SendCallKey` (Olm, to-device), the keys
    # of the others come from `matrix` as OnCallKey, taken only from the
    # device the occupancy names for their sender.

    method MegolmSync {jid} {
        if {![dict exists $Sess $jid] || [$self ModeOf $jid] ne "megolm"} return
        if {[dict exists $Syncing $jid]} { dict set Syncing $jid 2; return }
        dict set Syncing $jid 1
        set me [$self SelfKey $jid]
        set jids [dict getdef $Jids $jid {}]
        set gen [dict get $Sess $jid gen_n]
        set live {}
        foreach {k m} [$self Live $jid] {
            if {$k eq $me} continue
            lappend live $k
            set full [dict getdef $jids $k ""]
            set d [dict getdef [dict getdef $Devs $jid {}] $k {}]
            if {$full eq ""} {
                if {$d ne ""} { dict unset Devs $jid $k }
                continue
            }
            if {$d ne "" && [dict get $d full] eq $full} continue
            dict set Devs $jid $k [dict create full $full state asking dev {}]
            if {[catch {$client matrix ResolveDevice $full [mymethod Resolved $jid $gen $k $full]} err]} {
                jlog warn "muxvoice: $jid: the device of $full not asked: $err"
                dict set Devs $jid $k state none
            }
        }
        if {[dict exists $Devs $jid]} {
            dict for {k d} [dict get $Devs $jid] { if {$k ni $live} { dict unset Devs $jid $k } }
        }
        dict unset Syncing $jid
        set who {}
        dict for {k d} [dict getdef $Devs $jid {}] {
            if {[dict get $d state] ne "ok" || [dict get $d dev trust] eq "blocked"
                    || ![$client matrix CallKeyGoes [dict get $d dev mxid] [dict get $d dev device]]} continue
            lappend who "$k|[dict get $d dev mxid]|[dict get $d dev device]"
        }
        $self PolicyMembers $jid $who
        $self Touch $jid
    }

    # matrix ResolveDevice's answer for occupant K's full JID FULL: D
    # {mxid device trust}, or {} for no published device of that user.
    method Resolved {jid gen k full d} {
        if {![dict exists $Sess $jid] || [dict get $Sess $jid gen_n] != $gen} return
        set cur [dict getdef [dict getdef $Devs $jid {}] $k {}]
        if {$cur eq "" || [dict get $cur full] ne $full} return
        if {$d eq "" || ![dict exists $d mxid] || ![dict exists $d device]} {
            jlog warn "muxvoice: $jid: $full is no published device of its user: no call key to or from it"
            dict set Devs $jid $k [dict create full $full state none dev {}]
        } else {
            dict set Devs $jid $k [dict create full $full state ok \
                dev [dict create mxid [dict get $d mxid] device [dict get $d device] trust [dict getdef $d trust unverified]]]
            # The keys that came from that device before it was known here.
            set held [dict getdef $HeldKeys $jid {}]
            set rest {}
            set mine {}
            foreach h $held {
                if {[lindex $h 1] eq [dict get $d mxid] && [lindex $h 2] eq [dict get $d device]} {
                    lappend mine $h
                } else {
                    lappend rest $h
                }
            }
            if {[llength $mine]} {
                dict set HeldKeys $jid $rest
                $self PruneHeld $jid
                foreach h $mine {
                    if {[dict get [lindex $h 4] at] < [tacky::clock milliseconds] - [V MG_HELD_MS]} continue
                    tacky::clock after idle [list catch [mymethod OnCallKey {*}$h]]
                }
            }
        }
        if {[dict exists $Syncing $jid]} return
        $self MegolmSync $jid
    }

    # The held keys of call JID older than MG_HELD_MS dropped (never used).
    method PruneHeld {jid {now ""}} {
        if {![dict exists $HeldKeys $jid]} return
        if {$now eq ""} { set now [tacky::clock milliseconds] }
        set keep {}
        foreach h [dict get $HeldKeys $jid] {
            if {$now - [dict get [lindex $h 4] at] <= [V MG_HELD_MS]} {
                lappend keep $h
            } else {
                jlog inform "muxvoice: $jid: a held call key from [lindex $h 1] [lindex $h 2], whose device the call never named: dropped"
            }
        }
        if {[llength $keep]} { dict set HeldKeys $jid $keep } else { dict unset HeldKeys $jid }
    }

    # The Ed25519 identity key the matrix module holds for MXID's DEVICE
    # ("" for none).
    method DeviceEd {mxid device} {
        if {[catch {$client matrix devices -mxid $mxid} devs]} { return "" }
        foreach d $devs {
            if {[dict getdef $d device_id ""] eq $device && ![dict getdef $d gone 0]} { return [dict getdef $d ed25519 ""] }
        }
        return ""
    }

    # A user's devices changed (matrix <KeyChanged>, <NewDevice>, <DeviceTrust>):
    # the participants that are theirs asked again.
    method OnDevicesChanged {args} {
        set mxid [dict getdef $args -mxid ""]
        foreach jid [dict keys $Devs] {
            set again 0
            dict for {k d} [dict get $Devs $jid] {
                if {[dict get $d state] eq "asking"} continue
                if {$mxid eq "" || ([dict get $d state] eq "ok" && [dict get $d dev mxid] eq $mxid)
                        || [dict get $d state] eq "none"} {
                    dict unset Devs $jid $k
                    set again 1
                }
            }
            if {$again} { $self MegolmSync $jid }
        }
    }

    # Who the channel's people are to us changed (matrix <Members>): whose
    # device may have our key is asked again.
    method OnMembers {args} { $self MegolmSync [dict getdef $args -jid ""] }

    # The key policy's send: our key INDEX to the participant TO
    # (occupant|mxid|device) over Olm, io.element.call.encryption_keys
    # naming the channel's Megolm room and us (megolm-0 §9).
    method PolicySend {jid to index} {
        if {![dict exists $Sess $jid] || ![dict exists $Calls $jid]} return
        lassign [split $to |] k mxid dev
        set key [dict getdef [dict get $Sess $jid keys] $index ""]
        if {$key eq ""} return
        if {[catch {list [$client matrix OwnMxid] [$client matrix OwnDevice]} own]} {
            jlog warn "muxvoice: $jid: no Matrix device of ours: our frame key $index not sent: $own"
            return
        }
        lassign $own mymx mydev
        set room [dict get $Calls $jid room_id]
        set c [CallKeyContent $room $mydev [$self SelfKey $jid] A $index $key \
            [tacky::clock milliseconds] $mymx std]
        if {[catch {$client matrix SendCallKey [list $mxid $dev] $room $c \
                [mymethod KeyUnreached $jid $k $index]} err]} {
            jlog warn "muxvoice: $jid: our frame key $index to $k not sent: $err"
            return
        }
        dict set Sess $jid sent_to $k [list $dev $index]
    }

    method PolicyUsed {jid} { $self Touch $jid }

    # matrix SendCallKey's answer: the devices with no Olm session to reach
    # them by (UNREACHED), and those whose <to-device/> was refused (FAILED,
    # matrix ToDevice's second word).
    method KeyUnreached {jid k index unreached {failed {}}} {
        if {[llength $unreached] || [llength $failed]} {
            jlog inform "muxvoice: $jid: our frame key $index did not reach $k ($unreached $failed)"
            if {[dict exists $Sess $jid sent_to $k]} { dict unset Sess $jid sent_to $k }
        }
    }

    # An Olm-sealed call key from MXID's device DEVICE (the device the Olm
    # session authenticated) for the Megolm room ROOM: 1 when it is a key
    # of one of our MUX calls, taken; 0 when it is none of ours.
    method OnCallKey {room mxid device content {held ""}} {
        set jid ""
        dict for {j c} $Calls {
            if {[dict getdef $c megolm 0] && $room ne "" && [dict getdef $c room_id ""] eq $room} { set jid $j }
        }
        if {$jid eq "" || ![dict exists $Sess $jid] || [dict get $Sess $jid state] ni {connecting joined resuming}} {
            jlog inform "muxvoice: a call key for $room, no call of ours: dropped"
            return 0
        }
        set claimed [CallKeyDevice $content]
        if {$claimed ne "" && $claimed ne $device} {
            jlog inform "muxvoice: $jid: a call key from $mxid claiming $claimed over $device's session: dropped"
            return 1
        }
        set live [dict keys [dict create {*}[$self Live $jid]]]
        set oid ""
        dict for {k d} [dict getdef $Devs $jid {}] {
            if {[dict get $d state] ne "ok" || $k ni $live} continue
            if {[dict get $d dev mxid] eq $mxid && [dict get $d dev device] eq $device
                    && [dict get $d dev trust] ne "blocked"} { set oid $k }
        }
        if {$oid eq ""} {
            if {$held ne ""} {
                # A held key played again once its device was named: still
                # no participant of that device (blocked, gone meanwhile).
                jlog inform "muxvoice: $jid: a held call key from $mxid $device, which the call names for nobody: dropped"
                return 1
            }
            # A participant's key comes as soon as it sees us, often before
            # its occupancy item reaches us or its device is resolved here:
            # held, a few for a while, with the identity key the device had
            # when its Olm message came. Nothing is decided here: it is taken
            # only when Resolved names that very device in the occupancy, by
            # the rule above, and only while the device's identity key is
            # still that one; never on any other ground.
            set now [tacky::clock milliseconds]
            $self PruneHeld $jid $now
            set h [list $room $mxid $device $content [list at $now ed [$self DeviceEd $mxid $device]]]
            dict set HeldKeys $jid [lrange [linsert [dict getdef $HeldKeys $jid {}] end $h] end-[expr {[V MG_HELD_MAX] - 1}] end]
            tacky::clock after [expr {[V MG_HELD_MS] + 50}] [list catch [mymethod PruneHeld $jid]]
            # The occupancy may not have named them yet because its event
            # was held back or lost on the way (OnKeys): read it again.
            $self Refetch $jid
            return 1
        }
        if {$held ne ""} {
            set ed [$self DeviceEd $mxid $device]
            if {[dict get $held ed] eq "" || $ed ne [dict get $held ed]} {
                jlog inform "muxvoice: $jid: a held call key from $mxid $device, whose identity key is not the device's now: refused"
                return 1
            }
        }
        set ik [CallKeyOf $content]
        if {$ik eq ""} {
            jlog inform "muxvoice: $jid: a malformed call key from $mxid $device: dropped"
            return 1
        }
        lassign $ik index key
        $self OnFrameKey $jid $oid $index $key
        return 1
    }

    # Each other participant's device as <State>'s keys.megolm rows
    # (GroupcallKeyDevice).
    method MegolmRows {jid} {
        set me [$self SelfKey $jid]
        set jids [dict getdef $Jids $jid {}]
        set rows {}
        foreach {k m} [$self Live $jid] {
            if {$k eq $me} continue
            set d [dict getdef [dict getdef $Devs $jid {}] $k {}]
            set state [expr {$d eq "" ? ([dict exists $jids $k] ? "asking" : "none") : [dict get $d state]}]
            set dev [expr {$state eq "ok" ? [dict get $d dev] : {}}]
            lappend rows [dict create occupant_id $k jid [dict getdef $jids $k ""] \
                user_id [dict getdef $dev mxid ""] device_id [dict getdef $dev device ""] \
                trust [dict getdef $dev trust ""] state $state]
        }
        return $rows
    }

    method SessJoined {jid} {}

    # In the call: our state said at once.
    method SessPeers {jid} { $self SendVoiceState $jid }

    # An encrypted call's hourly key.
    method TickHook {jid now} {
        if {[$self ModeOf $jid] eq "megolm"} {
            $self PolicyTick $jid $now
            return
        }
        set s [dict get $Sess $jid]
        if {[dict get $s e2ee] in {"" none} || [dict get $s key_index] < 0} return
        if {$now - [dict getdef $s key_made $now] >= [V ROTATE_MS]} {
            $self NewKey $jid [expr {[dict get $s key_index] + 1}]
        }
    }

    # Leaving: the courtesy <leave/> (LiveKit's leave is the engine's).
    method LeaveSignal {jid s} {
        if {[$client iq IsLive]} {
            $client iq request -type set -to $jid -payload [j leave -ns $NS] -command [list apply {{args} {}}]
        }
    }

    method LeaveDone {jid s reason} {
        if {$reason ne "left" && [dict exists $Calls $jid]} {
            dict set Ended $jid [dict create at [tacky::clock milliseconds] \
                stand [$self Standing $jid]]
        } else {
            dict unset Ended $jid
        }
        dict unset Calls $jid
        dict unset Seen $jid
        dict unset Devs $jid
        dict unset HeldKeys $jid
        tacky::clock after 0 [list catch [mymethod DropUnwatched $jid]]
    }

    # Still asking for the token: no further. A <join/> on its way is
    # answered yet, and the service then counts us in for a while: that
    # answer is what the <leave/> waits for (OnJoinAnswer, GiveBack). Sent
    # now it would be read before the service, which asks the SFU first, has
    # anything to take back.
    method LeavePending {jid {reason left}} {
        if {![dict exists $Calls $jid]} return
        set c [dict get $Calls $jid]
        if {[dict exists $c sent]} {
            dict set GivenUp [dict get $c gen] [dict create jid $jid pub [lindex [dict getdef $c kp {}] 1]]
        }
        dict unset Calls $jid
        $client emit groupcall <Left> -jid $jid -chat $jid -reason $reason -kind $KIND
        if {![dict exists $c sent]} { $self GiveBack $jid }
        tacky::clock after 0 [list catch [mymethod DropUnwatched $jid]]
    }

    # The channels a join of ours is asked for, with no session yet.
    method Pending {} {
        lmap jid [dict keys $Calls] { if {[dict exists $Sess $jid]} continue; set jid }
    }

    # The token a given-up join of $jid was given is not used: <leave/>, by
    # which the service stops counting us at once. Not while a later join of
    # ours is asking or in (the leave would be read as that one's: its own
    # end gives this one back too), nor with our member in the call by
    # another device, whose place it is.
    method GiveBack {jid} {
        if {![dict exists $Given $jid] || [$self InCallOrAsking $jid]} return
        lassign [dict get $Given $jid] oid pub
        dict unset Given $jid
        if {![$self Elsewhere $jid $oid $pub]} { $self LeaveSignal $jid {} }
    }

    # Whether the occupancy has our member OID in the call by another
    # device: its item names a full JID or a call key that is not ours (PUB),
    # or neither.
    method Elsewhere {jid oid pub} {
        if {![dict exists [dict getdef $Members $jid {}] $oid]} { return 0 }
        set full [dict getdef [dict getdef $Jids $jid {}] $oid ""]
        if {$full ne ""} { return [expr {$full ne [jid norm [$client cget -jid]]}] }
        expr {$pub eq "" || [dict getdef [dict getdef $Pubs $jid {}] $oid ""] ne $pub}
    }

    # A server mute holds our microphone: our own unmute is refused, so the
    # host does not show it open.
    method MuteHook {jid on} {
        if {!$on && [$self ServerMuted $jid]} {
            error "set_mute: a moderator muted us in this voice channel"
        }
    }

    method MuteChanged {jid on} {
        if {![dict exists $Calls $jid]} return
        dict set Calls $jid muted $on
        $self SendVoiceState $jid
    }

    # No session yet: how the call is to begin (OnJoinAnswer).
    method AskedMute {jid on} {
        if {[dict exists $Calls $jid]} { dict set Calls $jid muted $on }
    }

    method AskedVideo {jid on} {
        if {![dict exists $Calls $jid]} return
        dict set Calls $jid camera $on
        if {$on} { dict set Calls $jid video 1 }
    }

    # What is on and off in our call in JID, in it or still asking, as
    # Join's STAND takes it: the microphone, the sound (and the microphone
    # as it was before the deafen), the camera. A shared screen is not in
    # it: a call starts without one.
    method Standing {jid} {
        set c [dict get $Calls $jid]
        set st [dict filter $c key video camera muted deaf muted_before_deaf]
        if {[dict exists $Sess $jid]} {
            set s [dict get $Sess $jid]
            foreach k {video camera muted deaf} { dict set st $k [dict get $s $k] }
            if {[dict get $s adding] ne ""} {
                # The camera on its way into the call (AddCamera).
                dict set st video 1
                dict set st camera [dict get $s adding]
            }
        }
        return $st
    }

    method ServerMuted {jid} {
        set mine [dict getdef [dict getdef $Members $jid {}] [$self SelfKey $jid] {}]
        dict getdef $mine server_mute 0
    }

    method GetKeys {} { dict keys $Members }
    method AskedKeys {} { dict keys $Calls }

    # A voice channel has the service's one SFU: no other connections
    # (livekit.tcl's SubsTick).
    method SubFoci {jid} { return {} }
    method SubToken {jid focus cmd} { {*}$cmd error "a voice channel has one SFU" }

    # The call's own voice state and its encryption; no ring was declined.
    method StateExtra {jid st} {
        dict unset st declined
        set me [$self SelfKey $jid]
        set mine [dict getdef [dict getdef $Members $jid {}] $me {}]
        set voice [expr {$mine eq "" ? [::tacky::muxvoice::Empty $me] : [dict remove $mine nick]}]
        if {[dict exists $Sess $jid]} {
            dict set voice self_mute [dict get $Sess $jid muted]
            dict set voice self_deaf [dict getdef [dict get $Sess $jid] deaf 0]
        }
        if {[dict exists $Calls $jid]} { dict set voice hand [dict get $Calls $jid hand] }
        # In the call what it runs, else what the channel says.
        dict set st voice $voice
        dict set st e2ee [expr {[dict exists $Sess $jid] ? [$self ModeOf $jid]
            : [dict getdef [dict getdef [dict getdef $Info $jid {}] info {}] e2ee none]}]
        dict set st listen_off [expr {[dict exists $Sess $jid] ? [dict getdef [dict get $Sess $jid] listen_off {}] : {}}]
        if {[dict exists $Sess $jid] && [dict get $Sess $jid e2ee] ni {"" none}} {
            dict set st keys [$self KeysView $jid]
        }
        return $st
    }

    # The SFU asked for a full rejoin: a new token from a new <join/>.
    method FetchToken {jid} {
        set n [dict get $Sess $jid gen_n]
        $client iq request -type set -to $jid -payload [$self JoinPayload $jid] \
            -command [mymethod OnToken $jid $n]
    }

    method OnToken {jid n stanza} {
        if {![$self Current $jid $n]} return
        set a [$self TokenOf $jid $stanza]
        if {[lindex $a 0] ne "ok"} {
            lassign $a - why code
            $self Fail $jid $code $why
            return
        }
        lassign $a - url token identity
        if {[dict exists $Calls $jid]} { dict set Calls $jid identity $identity }
        $self Connect $jid $url $token
    }

    # =====================================================================
    # Out of the room: out of its call
    # =====================================================================

    # Every call of ours (asking or in) in a channel of ROOM left, REASON on
    # <Left>; with CHANNELS, only in those.
    method OutOfRoom {room reason {channels ""}} {
        if {[catch {jid norm [jid bare $room]} room]} return
        set given [lmap {n g} $GivenUp { dict get $g jid }]
        foreach jid [lsort -unique [concat [dict keys $Calls] [dict keys $Sess] $given [dict keys $Given]]] {
            if {$channels ne ""} {
                if {$jid ni $channels} continue
            } elseif {$jid ne $room && [$self RoomOfChannel $jid] ne $room} {
                continue
            }
            # A given-up join there has nothing to give back any more.
            set GivenUp [dict filter $GivenUp script {n g} { expr {[dict get $g jid] ne $jid} }]
            dict unset Given $jid
            if {![$self InCallOrAsking $jid]} continue
            jlog inform "muxvoice: $jid: $reason; out of its call"
            if {[dict exists $Sess $jid]} {
                $self Leave $jid $reason
            } else {
                $self LeavePending $jid
                set GivenUp [dict filter $GivenUp script {n g} { expr {[dict get $g jid] ne $jid} }]
            }
        }
    }

    # mux <Left>: our leave of the room, or its destruction answered.
    method OnRoomLeft {args} {
        $self OutOfRoom [dict getdef $args -room ""] "we left the room"
        $self UnpinRoom [dict getdef $args -room ""]
    }

    method OnRoomChanged {args} {
        if {![dict getdef $args -gone 0]} return
        $self OutOfRoom [dict getdef $args -room ""] "the room was destroyed"
        $self UnpinRoom [dict getdef $args -room ""]
    }

    method OnChannelsChanged {args} {
        set removed {}
        foreach ch [dict getdef $args -removed {}] {
            if {![catch {jid norm $ch} ch]} { lappend removed $ch }
        }
        if {![llength $removed]} return
        $self OutOfRoom [dict getdef $args -room ""] "the channel was removed" $removed
        foreach ch $removed { $self Unpin $ch }
    }

    # The room's MUC face put us out (kicked 307, banned 301, membership
    # taken 321) or was destroyed: so is our membership, and the call goes.
    method OnMucLeft {args} {
        if {![dict getdef $args -involuntary 0]} return
        set codes [dict getdef $args -codes {}]
        # 333 is a technical removal (the service's legacy face going away,
        # a stream ending), no loss of membership: muc.tcl's rule.
        if {333 in $codes} return
        if {![llength [lmap c {301 307 321} { if {$c ni $codes} continue; set c }]]} return
        $self OutOfRoom [$self RoomOfChannel [dict getdef $args -jid ""]] "the room put us out"
    }

    method OnMucDestroyed {args} {
        set jid [dict getdef $args -jid ""]
        if {[catch {jid norm $jid} jid]} return
        set room [$self RoomOfChannel $jid]
        # A text channel destroyed alone is no room destroyed.
        if {$room ne $jid} return
        $self OutOfRoom $room "the room was destroyed"
        $self UnpinRoom $room
    }

    method OnClosing {args} {
        foreach jid [dict keys $Sess] { catch {$self Leave $jid closing} }
    }

    # =====================================================================
    # Which JIDs are ours
    # =====================================================================

    # client/ask.tcl groupWay. A voice channel an invite names is ours before
    # we know it: the join asks its disco#info first.
    method AskGroupWay {jid {kind ""}} {
        if {$kind ni {"" voice}} { error "groupWay: no kind \"$kind\"" }
        if {$jid ne "" && $kind ne "voice" && ![$self Handles $jid]} { return "" }
        list $client muxvoice
    }
    # The verbs of a way that are other methods here, or none: an invite of
    # ours is declined as any call invite is (XEP-0482).
    method Deafen {args} { $self set_deafen {*}$args }
    method Listen {args} { $self set_listen {*}$args }
    method Decline {args} { return 0 }

    method Handles {jid} {
        if {$jid eq "" || [catch {Bare $jid} b] || ![jid valid $b]} { return 0 }
        if {[dict exists $Info $b] || [dict exists $Calls $b] || [dict exists $Sess $b]} { return 1 }
        if {[catch {$client mux ChannelOf $b} c] || $c eq ""} {
            # A channel of a room we joined a moment ago, its room's list
            # not read yet: ours until its disco#info says what it is (a
            # join of it asks that first, Joinable: "this is no voice
            # channel" for any other), not a Muji call's by default.
            return [expr {![catch {$client mux Unlisted $b} u] && $u}]
        }
        expr {[dict get $c kind] eq "voice"}
    }

    # A channel's disco#info: its #info form kept, and mux told the room.
    method Learn {jid stanza} {
        set jid [Bare $jid]
        if {[xsearch $stanza -get @type] ne "result"} { return "" }
        set info [::tacky::muxvoice::info [lindex [xsearch $stanza query -ns $NS_INFO] 0]]
        if {$info eq ""} { return "" }
        # Whether its members see each other's JIDs (a MUX channel: members
        # only and non-anonymous): only then is a call key bound to OMEMO.
        set features [xsearch $stanza query -ns $NS_INFO feature -gather @var]
        dict set Info $jid [dict create info $info at [tacky::clock milliseconds] \
            private [expr {"muc_membersonly" in $features && "muc_nonanonymous" in $features}]]
        # The room is the channel's own service's: another domain's claim
        # is not believed.
        set room [dict get $info room]
        if {![catch {jid norm $room} room] && [jid valid $room] && [jid resource $room] eq ""
                && [jid username $room] ne "" && [jid domain $room] eq [jid domain $jid]} {
            # What the room's list taught of it (its requirements, a Megolm
            # channel's rotation, its heading) is kept: a voice channel's
            # disco#info names none of them.
            set keep ""
            catch {set keep [$client mux ChannelOf $jid]}
            if {$keep eq "" || [dict getdef $keep room ""] ne $room} { set keep [dict create room $room] }
            dict set keep kind voice
            # The clear mark on a voice channel, in its requirements or as a
            # feature: kept as the contradiction it is (mux Pin).
            set mark $::tacky::mux::NS_CLEAR
            if {$mark in $features || $mark in [xsearch $stanza query -ns $NS_INFO x field value -gather body]} {
                dict set keep requires [list {*}[dict getdef $keep requires {}] $mark]
            }
            catch {$client mux KeepChannel $jid $keep}
        }
        return $info
    }

    method AskInfo {jid cmd} {
        $client iq request -type get -to $jid -payload [j query -ns $NS_INFO] \
            -command [mymethod OnInfo $jid $cmd]
    }

    method OnInfo {jid cmd stanza} {
        set info [$self Learn $jid $stanza]
        {*}$cmd $info [stanza_error_text $stanza]
    }

    method RoomOfChannel {jid} {
        if {[catch {$client mux RoomOf $jid} room]} { return $jid }
        return $room
    }

    # =====================================================================
    # The occupancy node
    # =====================================================================

    # Follow a channel's occupancy: the kind kept before any answer (a
    # member is subscribed by the service itself), our own subscription
    # asked as well (a visitor's), and the items read.
    method Watch {jid {cmd ""} {onerror ""}} {
        dict unset Unwatched $jid
        catch {$client pubsub Remember $jid $NODE $KIND}
        if {![$client iq IsLive]} {
            if {$cmd ne ""} { {*}$cmd [$self Rows $jid] }
            return
        }
        $client pubsub Subscribe $jid $NODE $KIND [list apply {{args} {}}] [list apply {{args} {}}]
        $self Fetch $jid $cmd $onerror
    }

    method Fetch {jid {cmd ""} {onerror ""}} {
        $client iq request -type get -to $jid \
            -payload [j pubsub -ns $NS_PUBSUB { j items -node $NODE }] \
            -command [mymethod OnItems $jid $cmd $onerror]
    }

    method OnItems {jid cmd onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set why [stanza_error_text $stanza]
            jlog inform "muxvoice: $jid's occupancy not read: $why"
            if {$onerror ne ""} { {*}$onerror "The voice channel's participants could not be read: $why" }
            return
        }
        set before [$self Keys $jid]
        set m {}
        set pubs {}
        set jids {}
        foreach i [lrange [xsearch $stanza pubsub items item] 0 [expr {$MAX_ITEMS - 1}]] {
            set p [::tacky::muxvoice::participant $i]
            if {$p eq ""} continue
            dict set m [dict get $p occupant_id] $p
            set pub [::tacky::muxvoice::pubkey $i]
            if {$pub ne ""} { dict set pubs [dict get $p occupant_id] $pub }
            set f [::tacky::muxvoice::fulljid $i]
            if {$f ne ""} { dict set jids [dict get $p occupant_id] $f }
        }
        dict set Members $jid $m
        dict set Pubs $jid $pubs
        dict set Jids $jid $jids
        $self Moved $jid $before
        if {$cmd ne ""} { {*}$cmd [$self Rows $jid] }
    }

    # A notification of a channel's occupancy node (the pubsub module hands
    # it over only from a channel JID whose node we hold).
    method OnEvent {stanza} {
        set jid [Bare [xsearch $stanza -get @from]]
        set before [$self Keys $jid]
        set m [dict getdef $Members $jid {}]
        set pubs [dict getdef $Pubs $jid {}]
        set jids [dict getdef $Jids $jid {}]
        foreach ev [xsearch $stanza event -ns ${NS_PUBSUB}#event] {
            foreach sub [dict get $ev children] {
                if {[xsearch $sub -get @node] ne $NODE} continue
                switch -- [dict get $sub tag] {
                    purge - delete { set m {}; set pubs {}; set jids {} }
                    items {
                        foreach i [dict get $sub children] {
                            switch -- [dict get $i tag] {
                                item {
                                    set p [::tacky::muxvoice::participant $i]
                                    if {$p eq ""} continue
                                    if {![dict exists $m [dict get $p occupant_id]]
                                            && [dict size $m] >= $MAX_ITEMS} continue
                                    dict set m [dict get $p occupant_id] $p
                                    set pub [::tacky::muxvoice::pubkey $i]
                                    if {$pub ne ""} {
                                        dict set pubs [dict get $p occupant_id] $pub
                                    } else {
                                        dict unset pubs [dict get $p occupant_id]
                                    }
                                    set f [::tacky::muxvoice::fulljid $i]
                                    if {$f ne ""} {
                                        dict set jids [dict get $p occupant_id] $f
                                    } else {
                                        dict unset jids [dict get $p occupant_id]
                                    }
                                }
                                retract {
                                    dict unset m [xsearch $i -get @id]
                                    dict unset pubs [xsearch $i -get @id]
                                    dict unset jids [xsearch $i -get @id]
                                }
                            }
                        }
                    }
                }
            }
        }
        dict set Members $jid $m
        dict set Pubs $jid $pubs
        dict set Jids $jid $jids
        $self Moved $jid $before
    }

    method Keys {jid} { dict keys [dict getdef $Members $jid {}] }

    # The members changed (BEFORE their keys before): peers in and out of
    # our call, <Changed>, the host's state; a server mute on our own item
    # mutes our microphone as well.
    method Moved {jid before} {
        set live [$self Live $jid]
        set after [dict keys [dict create {*}$live]]
        set own [$self SelfKey $jid]
        if {[dict exists $Sess $jid]} {
            dict for {k p} [dict getdef $Members $jid {}] { dict set Seen $jid $k [dict get $p nick] }
            if {[dict get $Sess $jid state] in {connecting joined resuming}} {
                foreach k $after {
                    if {$k ne $own && $k ni $before} { $self PeerJoined $jid $k [dict get [dict create {*}$live] $k] }
                }
                foreach k $before {
                    if {$k ne $own && $k ni $after} { $self PeerLeft $jid $k "left the call" }
                }
            }
            $self Resubscribe $jid
            $self PairwiseSync $jid
            $self MegolmSync $jid
            if {[$self ServerMuted $jid] && ![dict get $Sess $jid muted]} {
                catch {$self SetMute -jid $jid -enabled 1}
            }
        }
        if {$before ne $after} {
            $client emit groupcall <Changed> -jid $jid -chat $jid \
                -active [expr {[llength $after] > 0}] -count [llength $after] \
                -joined [dict exists $Sess $jid] -kind $KIND
        }
        $self Touch $jid
    }

    method OnReady {args} {
        set Given {}
        # Headlines are not kept for us: every followed channel read again.
        if {[catch {$client pubsub subscriptionsKept $KIND} kept]} return
        foreach k $kept {
            lassign $k jid node
            if {$node ne $NODE} continue
            $self Fetch $jid
        }
    }

    # The occupancy as GroupcallVoice rows, with nicks.
    method Rows {jid} {
        set out {}
        foreach {k m} [$self Live $jid] {
            lappend out [dict merge [dict get $m extra voice] [dict create nick [dict get $m user]]]
        }
        return $out
    }

    # =====================================================================
    # Joining
    # =====================================================================

    method Refuse {verb why} {
        return -code error -errorcode [list TACKY GROUPCALL MUXVOICE] "$verb: $why"
    }

    method Start {args} {
        array set opts {-chat "" -video 0}
        array set opts $args
        if {$opts(-chat) eq ""} { error "start: -chat required" }
        $self Join [Bare $opts(-chat)] [expr {$opts(-video) ? 1 : 0}] 1 start
        return
    }

    method JoinVerb {args} {
        array set opts {-jid "" -video 0 -chat "" -id "" -timestamp "" -allow_downgrade 0}
        array set opts $args
        set jid [if {$opts(-jid) ne ""} {string cat $opts(-jid)} else {string cat $opts(-chat)}]
        if {$jid eq ""} { error "join: -jid required" }
        $self Join [Bare $jid] [expr {$opts(-video) ? 1 : 0}] 0 join \
            [expr {[string is true -strict $opts(-allow_downgrade)] ? 1 : 0}]
        return
    }

    # ALLOW 1: the user chose to join below the channel's pinned frame
    # encryption (JoinVerb's -allow_downgrade). STAND: how a call we were
    # moved out of stood (Standing), over VIDEO: this one begins so.
    method Join {jid video ours verb {allow 0} {stand {}}} {
        if {[dict exists $Calls $jid] || [dict exists $Sess $jid]} return
        if {!$Native} { ::tacky::core::build::refuse "groupcall $verb" livekit }
        if {[set why [$client calls Blocked]] ne ""} { $self Refuse $verb $why }
        calls_require_media $verb
        if {![$client iq IsLive]} { error "not connected" }
        # One voice channel at a time per room: the service takes us out of
        # the other, and so do we.
        set room [$self RoomOfChannel $jid]
        foreach other [lsort -unique [concat [dict keys $Calls] [dict keys $Sess]]] {
            if {$other ne $jid && [$self RoomOfChannel $other] eq $room} {
                $self LeaveVerb -jid $other
            }
        }
        dict set Calls $jid [dict merge [dict create state asking video $video camera $video ours $ours \
            identity "" muted 0 deaf 0 hand 0 gen [incr Seq] verb $verb allow $allow] $stand]
        set known [dict getdef $Info $jid {}]
        # A `none` is asked again: an admin may have turned encryption on.
        if {$known ne "" && [dict get $known info e2ee] ne "none" && [tacky::clock milliseconds] - [dict get $known at] < $INFO_TTL_MS} {
            tacky::clock after idle [mymethod Joinable $jid [dict get $Calls $jid gen] [dict get $known info] ""]
        } else {
            $self AskInfo $jid [mymethod Joinable $jid [dict get $Calls $jid gen]]
        }
    }

    method Asking {jid n} {
        expr {[dict exists $Calls $jid] && [dict get $Calls $jid gen] == $n
              && [dict get $Calls $jid state] eq "asking"}
    }

    # The channel's disco#info read: a voice channel on LiveKit whose frames
    # this device encrypts as it says, then <join/>.
    method Joinable {jid n info why} {
        if {![$self Asking $jid $n]} return
        if {$info eq ""} {
            $self Failed $jid "" [expr {$why eq "" ? "this is no voice channel" : "the voice channel did not answer ($why)"}]
            return
        }
        if {[dict get $info transport] ne "livekit"} {
            $self Failed $jid sfu-down "the voice channel has no media server ([dict get $info transport])"
            return
        }
        set e2ee [dict get $info e2ee]
        # No voice goes without media encryption, whatever the user allows.
        if {$e2ee eq "none"} {
            $self Failed $jid no-e2ee "this voice channel's media is not encrypted; an admin of the room can turn its encryption on"
            return
        }
        if {$e2ee ni {pairwise megolm}} {
            $self Failed $jid no-e2ee "the voice channel encrypts its media in a way this device cannot yet ($e2ee)"
            return
        }
        # The pin (mux-voice-0 §9): never below the strongest mode the
        # channel was seen with unless the user chose to; a stronger one
        # is the pin from now on.
        set pinned [$self PinOf $jid]
        if {[dict get $RANK $e2ee] < [dict get $RANK $pinned]} {
            if {![dict get $Calls $jid allow]} {
                $self Failed $jid e2ee-downgrade \
                    "the voice channel's encryption is weaker than before ($pinned before, $e2ee now)" \
                    [list -pinned $pinned]
                return
            }
            jlog inform "muxvoice: $jid: joined at $e2ee below its pinned $pinned, as the user chose"
        }
        if {$e2ee ne $pinned} { $self Pin $jid $e2ee [dict get $Calls $jid allow] }
        if {$e2ee eq "megolm"} {
            # A MatrixRTC session (§9.2, megolm-0 §9): our frame keys over
            # Olm to each participant's device, the channel's Megolm room
            # id named in them (the channel's as a room's, asked as its
            # room?join chat: every participant names the same room
            # whether or not it joined the channel's chat, and whether or
            # not the mux module has learnt the channel yet, which the
            # bare JID needs since 1.3.0-rc9). No Olm (the matrix module),
            # no frame hook, no join.
            if {![$client has matrix] || ![$self FrameCapable]
                    || [catch {$client matrix RoomIdOf $jid?join} room] || $room eq ""} {
                $self Failed $jid no-e2ee "this device cannot encrypt this voice channel's media"
                return
            }
            dict set Calls $jid megolm 1
            dict set Calls $jid room_id $room
        }
        if {$e2ee eq "pairwise"} {
            # Keys sealed to each participant (§9.1): our key pair for this
            # call, its public half in the <join/>. No frame hook, no join.
            if {![$self FrameCapable]} {
                $self Failed $jid no-e2ee "this device cannot encrypt this voice channel's media"
                return
            }
            dict set Calls $jid pairwise 1
            dict set Calls $jid kp [::tacky::crypto::generate_keypair]
        }
        $self JoinNow $jid $n
    }

    method JoinNow {jid n} {
        $self Watch $jid
        dict set Calls $jid sent 1
        $client iq request -type set -to $jid -payload [$self JoinPayload $jid] \
            -command [mymethod OnJoinAnswer $jid $n]
    }

    # The voice <join/>: with MUX's <guest/> for an anonymous account
    # (mux-0.md 8.1, since 1.3.0-rc1), and our public key in a pairwise
    # channel (§9.1, since 1.3.0-rc7; a rejoin keeps the call's key pair).
    method JoinPayload {{jid ""}} {
        set g ""
        catch {set g [$client GuestMark]}
        set pub ""
        if {$jid ne "" && [dict exists $Calls $jid kp]} { set pub [binary encode base64 [lindex [dict get $Calls $jid kp] 1]] }
        return [j join -ns $NS {
            if {$g ne ""} { j #as-is $g }
            if {$pub ne ""} { j key -pub $pub }
        }]
    }

    method OnJoinAnswer {jid n stanza} {
        if {![$self Asking $jid $n]} {
            # Given up meanwhile: the answer starts nothing.
            if {![dict exists $GivenUp $n]} return
            set pub [dict get $GivenUp $n pub]
            dict unset GivenUp $n
            set a [::tacky::muxvoice::answer $stanza]
            if {[xsearch $stanza -get @type] eq "result" && $a ne ""} {
                dict set Given $jid [list [dict get $a identity] $pub]
            }
            $self GiveBack $jid
            return
        }
        set a [$self TokenOf $jid $stanza]
        if {[lindex $a 0] ne "ok"} {
            lassign $a - why code
            $self Failed $jid $code $why
            return
        }
        dict unset Given $jid
        lassign $a - url token identity
        set c [dict get $Calls $jid]
        dict set Calls $jid identity $identity
        dict set Calls $jid state joined
        set video [dict get $c video]
        set camera [dict get $c camera]
        # The camera off, and a backend that can add it later: no camera is
        # opened for the join.
        if {!$camera && [$self AddsTracks]} { set video 0 }
        dict set Sess $jid [dict create jid $jid chat $jid room "" \
            state joining gen A video $video ours [dict get $c ours] \
            focus [dict create gen A livekit_service_url $url alias ""] jwt "" sfu "" \
            member_id "" delay_id "" event_id "" created [tacky::clock milliseconds] \
            since 0 lk "" ws "" ws_error "" pcs {} cryptor "" e2ee "" pending_keys {} peer_keys {} policy "" key_index -1 keys {} key_last -1 sent_to {} held_keys {} \
            participants {} identities {} streams {} track_ids {} preview {} published {} lost {} pub_busy 0 sub_sdp "" tries 0 lost_at "" resume "" restart "" refresh "" \
            tick "" left_sent 0 warning "" peers {} gen_n [incr Seq] verb [dict get $c verb] sid "" \
            camera $camera adding "" muted [dict get $c muted] got_keys {} held {} unsubscribed {} key_wait {} resent {} \
            speakers {} mutes {} level_timer "" level_sent "" \
            screen {} sharing {} screens {} lktracks {} track_src {} deaf [dict get $c deaf] audio_sids {} listen_off {} \
            watch {} watch_told {} screen_sids {} gated {} screen_last {}]
        $self Touch $jid
        if {[dict get $c ours]} {
            $client emit groupcall <Started> -jid $jid -chat $jid -kind $KIND -focus [$self FocusView $jid]
        }
        $self Connect $jid $url $token
    }

    # The channel's pinned frame encryption: megolm, pairwise, none (no pin).
    method PinOf {jid} {
        dict getdef [dict getdef $Pins $jid {}] mode none
    }

    # MODE pinned for the channel: a stronger one than its pin, or with
    # DOWN (the user's choice) a weaker one.
    method Pin {jid mode {down 0}} {
        set was [$self PinOf $jid]
        if {$mode eq $was} return
        if {!$down && [dict get $RANK $mode] < [dict get $RANK $was]} return
        set v [dict create mode $mode room [$self RoomOfChannel $jid]]
        dict set Pins $jid $v
        if {$store ne ""} {
            catch {$store commit [list [::tacky::core::storage::op_module_put_text $accountId \
                muxvoice pin:$jid $v]]}
        }
    }

    method Unpin {jid} {
        if {![dict exists $Pins $jid]} return
        dict unset Pins $jid
        if {$store ne ""} {
            catch {$store commit [list [::tacky::core::storage::op_module_delete $accountId muxvoice pin:$jid]]}
        }
    }

    # Every pin of ROOM's channels dropped (out of the room, or it is gone).
    method UnpinRoom {room} {
        if {[catch {jid norm [jid bare $room]} room]} return
        dict for {jid v} $Pins {
            if {$jid eq $room || [dict get $v room] eq $room} { $self Unpin $jid }
        }
    }

    # A <join/> answer: {ok URL TOKEN IDENTITY} or {error WHY CODE}.
    method TokenOf {jid stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set cond [dict get [stanza_error $stanza] condition]
            set app ""
            foreach a {channel-full sfu-down not-member banned} {
                if {[llength [xsearch $stanza error $a -ns $NS]]} { set app $a }
            }
            set code [if {$app ne ""} {string cat $app} else {string cat $cond}]
            set why [stanza_error_text $stanza]
            if {$why eq "" || $why eq $cond} {
                set why [dict getdef $JoinWords $code "the voice channel refused us ($cond)"]
            }
            return [list error $why $code]
        }
        set a [::tacky::muxvoice::answer $stanza]
        if {$a eq "" || [dict get $a token] eq "" || [dict get $a identity] eq ""} {
            return [list error "the voice channel gave no token" ""]
        }
        # The mode we joined for, and no other: an answer saying none to a
        # pairwise join is a downgrade, one saying more than we
        # asked for a call we have no keys for.
        set want [$self ModeOf $jid]
        if {[dict get $a e2ee] ne $want} {
            return [list error "the voice channel no longer encrypts its media as it said ([dict get $a e2ee])" no-e2ee]
        }
        set private [expr {![catch {tacky_setting_get $client matrix_rtc_private_focus 0} v] && $v eq "1"}]
        # wss: and public; with matrix_rtc_private_focus (a test rig) also a
        # private or loopback host, and ws: there alone (never a public ws:).
        set url [dict get $a url]
        set ok [UrlOk $url {wss} $private]
        if {!$ok && $private && [UrlOk $url {ws} 1] && ![UrlOk $url {ws} 0]} { set ok 1 }
        if {!$ok} {
            return [list error "the voice channel named a media server this device does not dial: [dict get $a url]" focus-untrusted]
        }
        list ok [dict get $a url] [dict get $a token] [dict get $a identity]
    }

    # A join that did not get to the SFU: <Warning> (with MORE's args),
    # <StartFailed> for our own start, <Left>.
    method Failed {jid code why {more {}}} {
        if {![dict exists $Calls $jid]} return
        set c [dict get $Calls $jid]
        dict unset Calls $jid
        tacky::clock after 0 [list catch [mymethod DropUnwatched $jid]]
        jlog inform "muxvoice: $jid: $why"
        $client emit groupcall <Warning> -jid $jid -reason $why -kind $KIND \
            {*}[expr {$code eq "" ? {} : [list -code $code]}] {*}$more
        if {[dict get $c ours]} {
            $client emit groupcall <StartFailed> -chat $jid -reason $why -kind $KIND
        }
        $client emit groupcall <Left> -jid $jid -chat $jid -reason $why -kind $KIND
        $self GiveBack $jid
    }

    # <state/>: what we say of ourselves, whole (not the engine's
    # SendState, which emits groupcall <State>).
    method SendVoiceState {jid} {
        if {![dict exists $Calls $jid] || ![$client iq IsLive]} return
        set c [dict get $Calls $jid]
        set muted [expr {[dict exists $Sess $jid] ? [dict get $Sess $jid muted] : [dict get $c muted]}]
        set hand [expr {[dict get $c hand] && [$self IsStage $jid]}]
        $client iq request -type set -to $jid -payload [j state -ns $NS {
            if {$muted} { j self-mute }
            if {[dict get $c deaf]} { j self-deaf }
            if {$hand} { j hand }
        }] -command [mymethod OnVoiceState $jid]
    }

    # The service's answer to our <state/>: a refusal is logged (what the
    # others see of us is then the item as it was).
    method OnVoiceState {jid stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set e [stanza_error $stanza]
        jlog warn "muxvoice: $jid refused our <state/>: [dict get $e condition] [dict getdef $e text {}]"
    }

    # Whether JID is a stage channel, as its disco#info said at the join.
    method IsStage {jid} {
        dict getdef [dict getdef [dict getdef $Info $jid {}] info {}] stage 0
    }

    # =====================================================================
    # groupcall's other verbs on a voice channel
    # =====================================================================

    method InCallOrAsking {jid} {
        expr {[dict exists $Calls $jid] || [dict exists $Sess $jid]}
    }

    method Liveness {jid {chat ""}} {
        set jid [Bare $jid]
        if {[dict exists $Sess $jid]} { return 1 }
        if {![dict exists $Members $jid]} { return "" }
        expr {[dict size [dict get $Members $jid]] > 0}
    }

    # groupcall invite on a voice channel: XEP-0482 with <voice/>, to TO.
    method Invite {args} {
        array set opts {-jid "" -to ""}
        array set opts $args
        set jid [Bare $opts(-jid)]
        set to [jid norm [jid bare $opts(-to)]]
        set video [expr {[dict exists $Sess $jid] && [dict get $Sess $jid video]}]
        set node [j invite -ns $NS_INVITES -id [::tacky::muxvoice::Rand] \
            -video [expr {$video ? "true" : "false"}] -multi true {
            j voice -ns $NS -channel $jid
        }]
        $client groupcall SendToChat $to $node chat $jid
        return
    }

    # =====================================================================
    # Moved
    # =====================================================================

    method OnMessage {stanza} {
        set ks [lindex [xsearch $stanza keys -ns $NS] 0]
        if {$ks ne ""} {
            $self OnKeys $stanza $ks
            return 1
        }
        set mv [lindex [xsearch $stanza moved -ns $NS] 0]
        if {$mv eq ""} { return 0 }
        set from [xsearch $stanza -get @from]
        # Only the channel of our call, from its bare JID, moves us; or
        # the channel of a call the SFU ended a moment ago (the removal
        # overtook this headline).
        if {$from eq "" || [catch {jid norm $from} from] || [jid resource $from] ne ""} {
            return 1
        }
        # What was off in it stays off in the next: a microphone muted, or
        # muted by the deafen, is not opened to a channel others chose.
        if {[dict exists $Calls $from]} {
            set stand [$self Standing $from]
            dict unset Ended $from
            $self LeaveVerb -jid $from
        } elseif {[dict exists $Ended $from]
                && [tacky::clock milliseconds] - [dict get $Ended $from at] <= [V MOVED_GRACE_MS]} {
            set stand [dict get $Ended $from stand]
            dict unset Ended $from
        } else {
            return 1
        }
        set to [xsearch $mv -get @to]
        set by [xsearch $mv -get @by]
        set acc [jid norm [jid bare [$client cget -jid]]]
        if {$to ne "" && ![catch {jid norm $to} to] && [jid valid $to] && [jid resource $to] eq ""
                && [jid domain $to] eq [jid domain $from]
                && [$self RoomOfChannel $to] eq [$self RoomOfChannel $from]} {
            $client emit muxvoice <Moved> -acc $acc -jid $from -to $to -by $by
            if {[catch {$self Join $to [dict get $stand video] 0 join 0 $stand} err]} {
                jlog inform "muxvoice: the move to $to not followed: $err"
            }
        } else {
            $client emit muxvoice <Moved> -acc $acc -jid $from -to "" -by $by
        }
        return 1
    }

    # =====================================================================
    # The host's methods
    # =====================================================================

    method Opts {method defaults argv} {
        set o [dict merge {-jid "" -command "" -onerror ""} $defaults $argv]
        dict set o -onerror [tacky_onerror $client muxvoice $method \
            [dict get $o -command] [dict get $o -onerror]]
        if {[dict get $o -jid] eq "" || ![jid valid [dict get $o -jid]]} {
            error "muxvoice $method: -jid must be a channel's bare JID"
        }
        dict set o -jid [Bare [dict get $o -jid]]
        return $o
    }

    method Reply {command value} {
        if {$command ne ""} { {*}$command $value }
    }

    method watch {args} {
        set o [$self Opts watch {} $args]
        $self Watch [dict get $o -jid] [mymethod Reply [dict get $o -command]] [dict get $o -onerror]
    }

    method unwatch {args} {
        set o [$self Opts unwatch {} $args]
        set jid [dict get $o -jid]
        # In the channel's call (or asking to be) the occupancy is the
        # call's too: who joins, whom our frame key goes to, who left. A
        # host that stops looking at the channel then (its list's row
        # turning from the channel's into the call's, right after the join)
        # leaves the subscription in place; it goes when the call ends
        # (DropUnwatched).
        if {[$self InCallOrAsking $jid]} {
            dict set Unwatched $jid 1
            $self Reply [dict get $o -command] ""
            return
        }
        $self Unwatch $jid
        $self Reply [dict get $o -command] ""
    }

    method Unwatch {jid} {
        dict unset Unwatched $jid
        catch {$client pubsub ForgetKind $jid $NODE $KIND}
        if {[$client iq IsLive]} {
            $client pubsub Unsubscribe $jid $NODE "" [list apply {{args} {}}] [list apply {{args} {}}]
        }
        if {![$self InCallOrAsking $jid]} {
            set before [$self Keys $jid]
            dict unset Members $jid
            dict unset Pubs $jid
            if {[llength $before]} { $self Moved $jid $before }
        }
    }

    # A call over: the unwatch its host said during it, done now (unless
    # a join or a watch came meanwhile).
    method DropUnwatched {jid} {
        if {![dict exists $Unwatched $jid] || [$self InCallOrAsking $jid]} return
        $self Unwatch $jid
    }

    method channel {args} {
        set o [$self Opts channel {} $args]
        $self AskInfo [dict get $o -jid] [mymethod OnInfoAsked [dict get $o -command] [dict get $o -onerror]]
    }

    method OnInfoAsked {command onerror info why} {
        if {$info eq ""} {
            {*}$onerror [if {$why eq ""} {string cat "That is no voice channel"} else {string cat $why}]
            return
        }
        $self Reply $command $info
    }

    tackymethod set_deafen {args} {
        array set opts {-jid "" -enabled 1}
        array set opts $args
        if {![jid valid $opts(-jid)]} { error "set_deafen: -jid required" }
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} { error "set_deafen: not in the voice channel $jid" }
        set on [expr {$opts(-enabled) ? 1 : 0}]
        $self SetDeafen -jid $jid -enabled $on
        if {[dict get $Calls $jid deaf] == $on} return
        dict set Calls $jid deaf $on
        # Deafened is muted too (mux-voice-0 §5.2's <self-mute/><self-deaf/>):
        # the microphone goes off with the deafen, and the undeafen puts it
        # back as it was (left off when it was muted before). One <state/>
        # either way: SetMute's MuteChanged sends it, else we do.
        set muted [dict get $Sess $jid muted]
        if {$on} {
            dict set Calls $jid muted_before_deaf $muted
            if {!$muted} {
                $self SetMute -jid $jid -enabled 1
                return
            }
        } else {
            set before [dict getdef [dict get $Calls $jid] muted_before_deaf 1]
            dict unset Calls $jid muted_before_deaf
            if {!$before && $muted && ![catch {$self SetMute -jid $jid -enabled 0}]} return
        }
        $self SendVoiceState $jid
        $self Touch $jid
        return
    }

    # "Mute for me": one participant's sound off for us alone (their
    # microphone and their screen's sound unsubscribed at the SFU), no
    # <state/>, nothing on the wire; livekit.tcl's SetListen.
    tackymethod set_listen {args} {
        array set opts {-jid "" -occupant_id "" -enabled 1}
        array set opts $args
        if {![jid valid $opts(-jid)]} { error "set_listen: -jid required" }
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} { error "set_listen: not in the voice channel $jid" }
        set occ $opts(-occupant_id)
        if {$occ eq ""} { error "set_listen: -occupant_id required" }
        set identity ""
        foreach {k m} [$self Live $jid] {
            if {$k eq $occ && $k ne [$self SelfKey $jid]} { set identity [IdentityOf $m]; break }
        }
        if {$identity eq ""} { error "set_listen: no participant $occ in $jid" }
        $self SetListen $jid $identity [expr {$opts(-enabled) ? 1 : 0}]
        return
    }

    tackymethod set_hand {args} {
        array set opts {-jid "" -raised 1}
        array set opts $args
        if {![jid valid $opts(-jid)]} { error "set_hand: -jid required" }
        set jid [Bare $opts(-jid)]
        if {![dict exists $Sess $jid]} { error "set_hand: not in the voice channel $jid" }
        set on [expr {$opts(-raised) ? 1 : 0}]
        # A hand is a stage channel's request to speak (mux-voice-0 §5.4):
        # the service refuses a <state/> with <hand/> elsewhere, and with it
        # the mute and deafen flags that <state/> carries.
        if {$on && ![$self IsStage $jid]} { error "set_hand: $jid is no stage channel" }
        if {[dict get $Calls $jid hand] == $on} return
        dict set Calls $jid hand $on
        $self SendVoiceState $jid
        $self Touch $jid
        return
    }

    method moderate {args} {
        set o [$self Opts moderate {-occupant_id "" -action "" -value 1 -media "" -until "" -to ""} $args]
        set jid [dict get $o -jid]
        set occ [dict get $o -occupant_id]
        if {$occ eq "" || [string length $occ] > 256} { error "muxvoice moderate: -occupant_id required" }
        set action [dict get $o -action]
        set on [expr {[string is true -strict [dict get $o -value]] ? 1 : 0}]
        set off [expr {$on ? {} : {-value 0}}]
        set media [dict get $o -media]
        switch -- $action {
            server_mute {
                if {$media ni {"" camera screen}} { error "muxvoice moderate: -media is camera or screen" }
                set child [j server-mute {*}$off {*}[expr {$media eq "" ? {} : [list -media $media]}]]
            }
            server_deaf { set child [j server-deaf {*}$off] }
            disconnect  { set child [j disconnect] }
            ban {
                set until [dict get $o -until]
                if {!$on} {
                    set child [j ban -value 0]
                } elseif {$until ne "" && $until ne "0"} {
                    if {![string is entier -strict $until]} { error "muxvoice moderate: -until is microseconds" }
                    set child [j ban -until [::tacky::muxvoice::Stamp $until]]
                } else {
                    set child [j ban]
                }
            }
            move {
                set to [dict get $o -to]
                if {$to eq "" || ![jid valid $to]} { error "muxvoice moderate: -to must be a channel's JID" }
                set child [j move -to [Bare $to]]
            }
            speaker { set child [j speaker {*}$off] }
            default { error "muxvoice moderate: unknown -action \"$action\"" }
        }
        set payload [j moderate -ns $NS -occupant-id $occ { j #as-is $child }]
        $client iq request -type set -to $jid -payload $payload \
            -command [mymethod OnModerated [dict get $o -command] [dict get $o -onerror]]
    }

    method OnModerated {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            $self Reply $command ""
            return
        }
        set cond [dict get [stanza_error $stanza] condition]
        foreach a {not-in-call sfu-down} {
            if {[llength [xsearch $stanza error $a -ns $NS]]} { set cond $a }
        }
        set why [stanza_error_text $stanza]
        if {$why eq "" || $why eq [dict get [stanza_error $stanza] condition]} {
            set why [dict getdef $ModerateWords $cond "The voice channel refused that ($cond)"]
        }
        {*}$onerror $why
    }
}

# A GroupcallVoice with nothing set, for OCC.
proc ::tacky::muxvoice::Empty {occ} {
    dict create occupant_id $occ since 0 self_mute 0 self_deaf 0 camera 0 screen 0 \
        speaker 0 server_mute 0 server_mute_by "" server_mute_camera 0 server_mute_screen 0 \
        server_deaf 0 server_deaf_by "" hand 0 hand_since 0
}

# A XEP-0082 stamp of microseconds US.
proc ::tacky::muxvoice::Stamp {us} {
    clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
}

proc ::tacky::muxvoice::Rand {} {
    binary encode hex [::tacky::crypto::random 16]
}

# The frame cryptor handed to tacky::media::e2ee for an encrypted voice call:
# tacky::livekit's (the same LiveKit cryptor MatrixRTC's calls use).
proc ::tacky::xmpp::client::muxvoice::Cryptor {c self verb args} {
    variable Ctx
    if {![info exists Ctx]} { set Ctx {} }
    set who [if {[lindex $args 0] eq $self} {string cat ""} else {lindex $args 0}]
    switch -- $verb {
        set_key   { ::tacky::livekit cryptor set_key $c $who [lindex $args 1] [lindex $args 2] }
        use_key   { if {$who eq ""} { ::tacky::livekit cryptor use $c [lindex $args 1] } }
        ratchet   { ::tacky::livekit cryptor ratchet $c $who [lindex $args 1] }
        sif       { ::tacky::livekit cryptor sif_trailer $c [lindex $args 0] }
        bind {
            lassign $args pc track participant dir
            if {$dir eq "recv"} { ::tacky::livekit cryptor bind_track $c $track $participant }
        }
        unbind    { catch {::tacky::livekit cryptor unbind_track $c [lindex $args 1]} }
        transform {
            set r [::tacky::livekit cryptor transform $c]
            dict lappend Ctx $c [lindex $r 1]
            return $r
        }
        close {
            foreach ctx [dict getdef $Ctx $c {}] { catch {::tacky::livekit cryptor release $ctx} }
            dict unset Ctx $c
            catch {::tacky::livekit cryptor free $c}
        }
        default   { error "muxvoice cryptor: unknown verb $verb" }
    }
    return
}
