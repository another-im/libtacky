if 0 {
    tacky_push - XEP-0357 Push Notifications, plus a multi-target
    session correlation on top (see ROADMAP-another-tacky.md #13).

    Checks disco#info on our own bare JID on every connect (mirrors
    avatar/vcard's own-bare-JID probe, not blocking's server-domain one: a
    push service is an account-level capability, not a server-wide one -- see
    axc_push_probe). enable/disable are plain IQ round trips; the App Server
    talks to the Push Service directly, this only tells our own server where
    to forward.

    Nothing here sets `pushModule`/`apushCalls`/`apushEncryptionPublicKey`
    -- those are entries in the caller's generic -options, as any other
    XEP-0004 field, and a plain XEP-0357 server ignores what it does not
    know. The one exception is the mute lists (below): pushModule and
    apushEncryptionPublicKey are read only to tell an apush registration
    (anotherim-server's mod_apush, the apushd App Server) from any other,
    which alone gets them.

    What this module *does* own, and what a caller must not reimplement
    itself (see the iOS session-correlation bug this was written to fix):
    a target's `enable` must reach the server within the same c2s session as
    every other target of the same device, because the server correlates them
    by session id, and that id does not survive a fresh (non-resume)
    reconnect. `set_target`/`remove_target` below declare *intent*
    ("this device wants these targets registered") rather than firing a
    one-shot IQ; the module persists that intent and re-sends every declared
    target together, atomically, on every fresh <Ready> -- so a caller that
    learns of two tokens (e.g. APNs then PushKit) at unpredictable, unrelated
    times never has to gamble on whether a reconnect happened in between.

    Tacky API:
        tacky push supported -acc $acc
            -> unknown|unsupported|supported (urn:xmpp:push:0)
        tacky push enable -acc $acc -serviceJid $jid -node $n
            ?-options {var1 val1 var2 val2 ...}? ?-command $cb? ?-onerror $ecb?
            -node is required: XEP-0357 §5 puts a node on every enable (the
            one the App Server handed out).
        tacky push disable -acc $acc -serviceJid $jid ?-node $n?
            ?-command $cb? ?-onerror $ecb?
            Callback: {*}$cb {} (one empty result) | {*}$ecb $message
            No -node at all disables every node for that service (XEP-0357
            §6); -node "" is a caller error, same as an empty -serviceJid.
            One-shot, imperative: fires now, once. For anything that must
            stay correlated with a sibling target, use set_target instead.
        tacky push set_target -acc $acc -serviceJid $jid -node $n
            ?-options {var1 val1 ...}? ?-muteLists 0|1? ?-sealedMentions 0|1?
            Declares a target this device wants registered, persistently.
            Sends its enable immediately if the session is ready; otherwise
            (and on every future fresh session) it goes out together with
            every other declared target, so two calls to set_target from two
            unrelated OS callbacks (APNs token, then PushKit token, in any
            order, at any time) always end up correlated once a session is
            up. Replaces a prior declaration for the same (serviceJid, node).
            ?-replaces $oldNode? (since 1.5.0): the target at the same
            service under the old node (a rotated token, a new endpoint) is
            removed as remove_target removes it, once this one is declared.
            An enable of a declared target the server refuses for a while
            or does not answer is sent again after 30 s, 2, 8 and 30 min,
            then hourly, until it is taken or a fresh session sends every
            target; one refused for good is not (since 1.5.0).
        tacky push remove_target -acc $acc -serviceJid $jid -node $n
            Un-declares a target and sends its disable immediately if ready;
            it is forgotten once the server answers that disable, and one
            the stream lost, or removed offline, goes when the stream is
            back, and one not answered after a while as an enable does
            (since 1.5.0). A set_public_target still waiting for its App
            Server declares nothing then: its -onerror is called.
        tacky push target_states -acc $acc
            -> the declared targets with their state (since 1.5.0), a list
            of {serviceJid J node N public 0|1 sealedMentions 0|1 state S
            ?step ... condition ... reason ... definitive ...?}: S is registered (the server
            took its enable this session), refused (the last <Refused> of
            it, whose step, condition, reason and definitive follow) or
            pending (no answer yet). For a host that starts after the
            events went by, or whose account got a new client (the main
            tier opened or closed, an account enabled again): a refusal is
            not kept over that, the target is pending until its new enable
            is answered.
        Events (since 1.5.0, the push review of 2026-12-22):
            push <Refused> -serviceJid J -public 0|1 -step register|enable
                -condition C -reason R -definitive 0|1 -retry SECONDS
            a public target's register command refused or answered with no
            secret (register), or a declared target's automatic enable
            refused or not answered (enable), each attempt; definitive when
            asking again will not help, retry the seconds until the module
            sends the enable again itself (0: it will not). Never the node.
            An outage is no refusal: what the link's loss left unanswered
            is not told, and goes when the stream is back.
            push <Accepted> -serviceJid J -public 0|1
            the enable of a target a <Refused> was told for was taken, or
            stands (a public one whose renewal alone was refused).
        Session upkeep: a resumed session keeps what the server took, so a
        host declaring its targets again after a resume sends nothing
        unchanged (an enable ten minutes old is renewed by the resume itself:
        the server may have dropped it unsaid), and a target declared while the stream was down goes
        when it resumes (since 1.5.0).
        Filters (since 1.5.0): where the account's disco#info names
        tigase:push:filter:muted:0 (Prosody's mod_cloud_notify_filters), a
        target that takes no mute lists -- a public one, or one with no
        apush field -- carries the chats muted without an end as
        <muted xmlns='tigase:push:filter:muted:0'><item jid=.../></muted>,
        enabled again when they change, unless the host declined with
        -muteLists 0; not a timed mute, whose end the filter cannot carry
        (the device leaves such a push out itself); not the module's groupchat rule
        `mentioned`, which reads XEP-0372 references only and would drop a
        mention by occupant id, by nick or under OMEMO.
        Sealed mentions (since 1.5.0, off unless the host asks): the server
        cannot read a mention sealed in an OMEMO 2 envelope or a Megolm
        event, so a mentions-only room that is encrypted gets no push for
        one. A target declared with set_target / set_public_target
        -sealedMentions 1 is woken for them where the account's disco#info
        names https://ns.another.im/push/sealed/0: its enable carries the
        flag apushSealed "1", the room stays on apushMentionsOnly. What the
        server can read there it judges as before; an encrypted message
        wakes the device by one silent push for all such rooms together, at
        most once in the server's window, and at once for one whose sender
        says that it names somebody (hints-0.md's <mention any='1'/>); one
        with any='0' wakes nobody. The envelope is of kind `sealed`: with
        `any` true it names the room (chat, name), else none.
        decrypt_envelope answers `fetch` true for it: the host shows nothing
        for the push, connects, and lets notify <Notify> tell a mention. In
        the clear stands only whether somebody is named, never who. On a
        locked phone, which cannot open them, nothing is told before the
        unlock.
        No flag, and so no wake: on a server without the feature, for a
        target without an apushEncryptionPublicKey (only an envelope says
        it), and while the installation setting muc_legacy_mentions is on
        (our nick in the words counts then, of which no sign speaks).
        target_states says whether it is in force (sealedMentions). Never
        by the quiet list: its pushes go out at high priority, and those
        that show nothing cost the app its priority with Google, calls
        included.
        Mute lists (apush only): an enable for a target whose -options
        carry pushModule or apushEncryptionPublicKey (an apush registration;
        the hosts set them) also carries list-multi fields this module
        fills from the account's own notification policy (notify ownLevel:
        chats mute/unmute, synced through the sync store (mute/<chat>), or a room's
        default of mentions only; a bookmark's XEP-0492 setting only ever
        takes a room off the lists, when it says `always` and nothing here
        set a policy for the room):
        apushMuted, one "<bare-jid>" or "<bare-jid> <unix-until>" per chat
        muted entirely, and apushMentionsOnly, one "<room-bare-jid> <nick>"
        per room that alerts on mentions only (our nick there, or the
        bookmark's), and (since 1.3.0, libtacky#57) apushQuiet, one
        "<bare-jid>", or "<room-bare-jid> <nick>" for a room, per chat that
        is quiet (notify set -quiet 1: pushed, marked silent unless it
        mentions us), each at most 1000 entries, latest mutes first, and
        any one left out when it is empty; and (since 1.3.0, libtacky#55)
        apushNickMentions "1" while the installation setting
        muc_legacy_mentions is on, for mod_apush to count our nick in a
        room's readable text as a mention (without it only an explicit
        mention or a reply is one), left out otherwise. A caller may not set them
        itself, but may decline them: set_target -muteLists 0 (default 1)
        keeps the target's enables free of these fields, now, after every
        reconnect (it is stored with the target) and when the lists change
        (that target is not enabled again then), and is never sent to the
        server itself; the host then filters mutes on the device. When the lists change (a mute, an unmute, a bookmark
        added or changed, a room joined or left, a mute's end passing),
        every declared apush target is enabled again with the new lists,
        once, after push_mute_debounce_ms (2000) of quiet. Other XEP-0357
        services get none of this, and neither does a public target
        (set_public_target), whatever its fields.
        What that discloses: mod_apush keeps every apush* field on the
        server, so the App Server never sees them; the user's own server
        learns the account's rooms, its nicks there and whom it muted, kept
        fresh on every change. A plain XEP-0357 server would forward the
        form to its App Server as publish-options (XEP-0357 §5): a host
        registers apush targets with an apush server only.
        tacky push support -acc $acc
            -> {standard S tacky {{jid J features {F ...}} ...} apush A} (since 1.2.17):
            standard is what `supported` answers (urn:xmpp:push:0 on our
            bare JID), tacky the services of the account's own server
            (search's sweep, `search services`) whose features name
            https://ns.another.im/push/*, each with those features alone; {} when there
            is none or the sweep has not answered. The two apart: a server
            with plain XEP-0357 (ejabberd's mod_push, Prosody's
            mod_cloud_notify) and no App Server of ours has `supported` and
            no tacky service. apush (since 1.5.0) 1 when the account's
            disco#info names https://ns.another.im/push/apush/0 (a mod_apush
            decides its pushes: set_public_target -options), else 0.
        tacky push set_public_target -acc $acc -serviceJid $jid -node $n
            -module $m ?-tag $t? ?-command $cb? ?-onerror $ecb?
            (since 1.2.17) A target at a public App Server (apushd's public
            path, push.another.im) for an account whose own server is not
            ours: runs the App Server's ad-hoc command
            https://ns.another.im/push/register/0 (push-module, node, tag), takes the
            `secret` it answers (XEP-0357 §5, bound to the module, the node,
            the tag and our domain), and declares the target as set_target
            does, persisted and enabled with every other target on each
            fresh session. Its enable's publish-options are pushModule,
            secret and apushTag (left out when -tag is "") and nothing else:
            never the mute lists or any other apush field, since the
            account's own server forwards every field to the App Server
            (§5) and both are someone else's. A refused command while the
            same target is declared keeps that one (its stored secret) and
            answers as a success. Declaring it again runs the command again,
            so a rotated key heals -- on a fresh session: within one, a
            resumed one included, declaring it again unchanged once it was
            registered answers with no command (since 1.5.0); an
            unchanged answer sends no second enable this session.
            ?-replaces $oldNode? as set_target's, once registered (or
            still registered, the command answered as a success). A refused
            or secretless command is push <Refused> -step register too.
            remove_target withdraws it. Callback: {*}$cb {} | {*}$ecb $message.
            ?-muteLists 0|1? (since 1.5.0, default 1): 0 keeps the account's
            muted chats from its server for this target, the lists below
            and the tigase filters alike; kept with the target.
            ?-sealedMentions 0|1? (since 1.5.0, default 0) as set_target's
            (Sealed mentions, above), where the lists go at all.
            ?-options {apushEncryptionPublicKey K apushCalls C apushRead R}?
            (since 1.5.0): for an account server that
            decides pushes as our own do (a mod_apush, anotherim-server's
            prosody/mod_apush): when the account's disco#info names
            https://ns.another.im/push/apush/0 the enable also carries these
            fields and, unless -muteLists 0, the mute lists, as an apush
            target at our own server does; the module there keeps every
            apush* field but apushTag from the App Server and seals its
            summary to the key. Without the feature they stay on the device
            and the enable is as above. Its enable waits for that answer on
            each fresh session; when none comes it goes without them, the
            account is asked once more, and it goes again with them on a
            yes. Only these three fields are taken. New ones, or another
            -muteLists, for a target that is registered are enabled with no
            new command, or despite a refused one.
        tacky push targets -acc $acc
            -> declared targets, as a list of {serviceJid ... node ... options ...}
            dicts (introspection/tests); a public one has `public 1`.
        tacky push encryption_public_key_base64 -acc $acc
            -> this account's apushEncryptionPublicKey value (base64),
            generating and persisting the keypair on first call.
        tacky push decrypt_envelope -acc $acc -envelope $bytes
            (-envelope is base64 on the wire) -> the summary mod_apush
            sealed, as a dict: v (2), kind (message, call, sealed or wake), account,
            and as the kind has them chat, name, nick, count, id,
            archive_id, media, and a room's message's mention (it mentions
            or replies to us: a mentions-only room is pushed for these
            alone), silent and quiet, each true or absent. `fetch` (since
            1.5.0) is this module's own word, true or absent: show nothing,
            connect (Sealed mentions, above). An envelope that
            does not open is an error.
        $client push decryptEnvelope $envelope
            -> the same dict. Raises a Tcl error (-errorcode {TACKY
            tacky::crypto ARG|CRYPTO ...}) on a malformed or forged envelope,
            or one that is not a JSON object.

    The envelope is tackycrypto's box under the label "apush-v2":
    version 1 || ephemeral X25519 key (32) || nonce (12) || AES-256-GCM
    tag (16) || ciphertext, sealed to the key registered as
    apushEncryptionPublicKey.
}

package require tacky::crypto
package require tacky::core

tacky::type tacky_push {
    typevariable NS urn:xmpp:push:0
    typevariable ENVELOPE_LABEL apush-v2
    typevariable PUBLISH_OPTIONS_NS http://jabber.org/protocol/pubsub#publish-options
    typevariable UNSET __push_node_unset__
    typevariable STORE_MODULE push
    typevariable STORE_KEY targets
    typevariable STORE_KEY_REMOVED removed_targets
    typevariable STORE_KEY_PRIV encryption_private_key
    typevariable STORE_KEY_PUB encryption_public_key
    typevariable STORE_KEY_MUTED_AT muted_at
    # The fields the module fills on an apush target's enable, never the
    # caller's.
    typevariable MUTE_FIELDS {apushMuted apushMentionsOnly apushQuiet}
    # The flag the module adds beside them when muc_legacy_mentions is on.
    typevariable NICK_FIELD apushNickMentions
    # The flag of a target that is woken for encrypted messages of rooms on
    # mentions only (Sealed mentions, above), and the server's word that it
    # knows it.
    typevariable SEALED_FIELD apushSealed
    typevariable SEALED_FEATURE https://ns.another.im/push/sealed/0
    # The fields the server writes itself (mod_apush), never the caller's.
    typevariable SERVER_FIELDS {apushAccount apushResource}
    typevariable MUTE_CAP 1000
    # apushd's registration command for a public target (set_public_target).
    typevariable NS_COMMANDS http://jabber.org/protocol/commands
    typevariable REGISTER_NODE https://ns.another.im/push/register/0
    # The account's server decides pushes as ours do (a mod_apush there):
    # a public target's apush fields may go to it.
    typevariable APUSH_FEATURE https://ns.another.im/push/apush/0
    # The fields set_public_target -options takes.
    typevariable PUBLIC_APUSH_FIELDS {apushEncryptionPublicKey apushCalls apushRead}
    typevariable DefaultMuteDebounceMs 2000
    # An automatic enable refused for a while or not answered is sent again
    # after these delays, the last one repeated (the push review of
    # 2026-12-22, M6): 30 s, 2, 8 and 30 min, then hourly.
    typevariable RetryDelaysMs {30000 120000 480000 1800000 3600000}
    # A refusal that sending again will not change: any but these
    # conditions, unless the error's type is wait.
    typevariable TRANSIENT {remote-server-timeout remote-server-not-found internal-server-error
        resource-constraint undefined-condition unknown recipient-unavailable}
    # The tigase push filters (mod_cloud_notify_filters, which Prosody's
    # admins install for Monal and Siskin): the account's disco#info names
    # them, the enable carries the chats whose pushes the server drops.
    typevariable FILTER_MUTED tigase:push:filter:muted:0

    variable client
    variable Support unknown
    # 1 when the account's disco#info named APUSH_FEATURE this session, 0
    # when it answered without it, unknown before. HeldForProbe: the keys of
    # public targets with apush fields whose enable waits for that answer.
    # ApushSure: that answer came; an error or a timeout is none, asked
    # once more (ProbeTimer, Reasked) and again on a resume. WentApush: key
    # -> whether that target's last enable carried its apush fields.
    variable Apush unknown
    # The same for SEALED_FEATURE; before the answer the last session's holds
    # (KeptLists), so that a sign-in sends no enable twice.
    variable SealedKnown unknown
    variable ApushSure 0
    variable ProbeTimer ""
    variable Reasked 0
    variable HeldForProbe {}
    variable WentApush {}
    variable Ready 0
    # Declared targets: dict, key = "$serviceJid\x1f$node" (\x1f so a JID or
    # node containing an ordinary separator can never collide), value = dict
    # {serviceJid ... node ... options ...}. Persisted as this dict's own
    # Tcl-list text -- it's already a valid Tcl value, no format of our own
    # to invent or drift from.
    variable Targets
    # Targets removed while no session was up: the same key and value shape
    # as Targets, persisted beside it, each disabled on the next fresh
    # <Ready> and dropped once the server has answered that disable.
    # Without it a device that dropped its token offline stayed registered
    # on the server for good (review 2026-09-29, L23).
    variable Removed
    # This account's push envelope keypair, raw 32-byte values. "" until EnsureEncryptionKeypair has run
    # once; generated and persisted on first use, not at construction, since
    # most accounts on most sessions never touch encrypted push at all.
    variable EncPriv ""
    variable EncPub ""
    # Mute lists (apush targets only, see the module doc). MutedAt: chat ->
    # when this device first saw it muted (milliseconds), persisted, so the
    # 1000-entry cap keeps the latest mutes. Sent: target key -> the lists
    # the server last took that target's enable with, so a change that
    # leaves them as they were sends nothing; Pending: the lists of an
    # enable not answered yet, which is not repeated meanwhile. A refused
    # enable is neither: the next look at the lists (a change, the next
    # <Ready>) sends it again. MuteTimer: the pending debounce;
    # UntilTimer: the next time a mute's end passes.
    variable MutedAt
    variable Sent
    variable Pending
    # Target key -> the target as the server took its enable this session
    # (a resume keeps it): a set_target that declares it again, unchanged,
    # sends nothing. A host declares its target at every start of its page,
    # and a fresh bind sent the same enable twice (an Android log of
    # 2026-11-03: at the <Ready> flush and 2.6 s later).
    variable Acked {}
    variable MuteTimer ""
    variable UntilTimer ""
    # The callbacks below carry a sequence number, never a target's key: a
    # failed one's errorInfo quotes its arguments, and the key holds the
    # node. KeyOf finds the key again.
    # Target key -> {seq target lists}, its last enable not answered yet: only
    # that one's answer counts (an earlier one's, or one of the stream
    # before a fresh session, may still time out), and declaring the same
    # again meanwhile sends nothing.
    variable Flying {}
    variable SendSeq 0
    # Key of Removed -> {seq} of its disable, while that is not answered.
    variable Disabling {}
    # set_public_target's commands not answered yet: seq -> what
    # OnPublicRegistered needs. Gone: key -> how often it was removed, so
    # that an answer to a command from before a removal declares nothing.
    variable Registering {}
    variable Gone {}
    # The push review of 2026-12-22. Retry: target key -> {timer attempt
    # seq} of an automatic enable, or a removed target's disable, to send
    # again (M6). Told: target key -> the
    # {step condition reason definitive} of the last <Refused> emitted for
    # it, until its enable is taken and told <Accepted> (H9). Registered: public target key -> {module tag}
    # whose register command was answered this session (a resume keeps
    # it, a fresh session clears it; TL5). Dirty: keys declared, or whose
    # enable was lost, while the stream was down, sent when it resumes.
    # Filters: 1 when the account's disco#info named FILTER_MUTED this
    # session, 0 when it answered without it, unknown before;
    # FSent: key -> the muted chats the target's last enable carried.
    variable Retry {}
    variable Told {}
    variable Registered {}
    variable Dirty {}
    # EnabledAt: key -> when the server last took its enable (OnResumed).
    variable Filters unknown
    variable FSent {}
    variable EnabledAt {}
    # A resume renews an enable this old, on every server (one with our push
    # module drops it as well): ejabberd's mod_push drops a registration for good when the push
    # service answers one publish with an error (a restart of it is enough),
    # says nothing, and the session, resumed for days, was woken no more.
    typevariable RENEW_MS 600000

    option -client -readonly yes

    # The two-tier store (client.tcl, "the call tier"): a call-tier client
    # has push too, so that every fresh session enables the device's
    # targets, the messages locked or not. Its own
    # store is a throwaway, so the declared targets live in accounts.db as
    # well, module_state push/declared of the account's row there, under K1:
    # {1 Targets Removed}, written with every change by either tier. A full
    # client takes that copy over its own .aps's (the call tier may have
    # declared or removed one meanwhile) and writes it out when there is
    # none yet. What K1 then shows is the push service's JID, the node (the
    # device's token or subscription) and the publish-options the host gave,
    # the envelope's public key among them: what the device's own push
    # registration already holds. And, for a target that takes the mute
    # lists (an opt-in, `push_server_mute_lists` in the app), the lists the
    # full tier last worked out (push/lists), which the call tier, with no
    # roster, bookmarks or notify of its own, sends as they were, rather than
    # none, which would undo the server's filter for as long as the messages
    # stay locked.
    typevariable CALL_KEY declared
    typevariable CALL_KEY_LISTS lists
    # full or call: the client's tier, read once.
    variable Tier full

    constructor args {
        $self configurelist $args
        set client $options(-client)
        catch {set Tier [$client tier]}
        set Targets [dict create]
        set Removed [dict create]
        if {$Tier ne "call"} {
            set stored [[$client store] module_get_text [$client account_id] \
                $STORE_MODULE $STORE_KEY]
            if {$stored ne ""} { set Targets $stored }
            set stored [[$client store] module_get_text [$client account_id] \
                $STORE_MODULE $STORE_KEY_REMOVED]
            if {$stored ne ""} { set Removed $stored }
        }
        $self AdoptCallCopy
        set MutedAt [dict create]
        set Sent [dict create]
        set Pending [dict create]
        set stored [[$client store] module_get_text [$client account_id] \
            $STORE_MODULE $STORE_KEY_MUTED_AT]
        if {$stored ne "" && ![catch {dict size $stored}]} { set MutedAt $stored }
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self notify:<Settings> [mymethod OnMuteSettings]
        foreach ev {bookmarks:<Changed> muc:<Joined> muc:<NickChanged> muc:<Left> muc:<Destroyed>} {
            $client bus subscribe $self $ev [mymethod MuteChanged]
        }
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Interrupted> [mymethod OnInterrupted]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {tacky::clock after cancel $MuteTimer}
        catch {tacky::clock after cancel $UntilTimer}
        catch {tacky::clock after cancel $ProbeTimer}
        dict for {tok u} $Unregistering { catch {tacky::clock after cancel [dict get $u timer]} }
        dict for {key r} $Retry { catch {tacky::clock after cancel [lindex $r 0]} }
    }

    # What the server took stays taken across a resume (Acked, Registered,
    # FSent; TL5); a fresh <Ready> starts them over.
    method OnDisconnect {args} {
        $self OnInterrupted
        set Support unknown
        set Apush unknown
        set SealedKnown unknown
        set ApushSure 0
    }

    # The link is down and the session brings it back by itself (no
    # <Disconnect> then, client.tcl OnInterrupted). What the server owes us
    # an answer for is stream management's to replay; a retry due and a
    # target held for the probe go when the stream resumes.
    method OnInterrupted {args} {
        set Ready 0
        foreach key [dict keys $Retry] {
            if {![dict exists $Flying $key]} { dict set Dirty $key 1 }
        }
        # A held one in flight too: what flies is what it was before.
        foreach key $HeldForProbe { dict set Dirty $key 1 }
        set HeldForProbe {}
        $self CancelRetries
    }

    # Whether what the iq module answers is the server's word: not with the
    # stream down, nor while this client gives its stream up (the account
    # closed, or handed to its next client with the stream still ready,
    # HandOver: every request is answered by failAll then).
    method Up {} { expr {$Ready && [$client iq cget -refuse] eq ""} }

    method CancelRetries {} {
        dict for {key r} $Retry { tacky::clock after cancel [lindex $r 0] }
        set Retry {}
        tacky::clock after cancel $ProbeTimer
        set ProbeTimer ""
        set Reasked 0
    }

    # Re-probed on every fresh session (the server or its push support could
    # change between sessions). A resume keeps whatever we already learned --
    # same reasoning as axc_push_ready(resumed=true): only re-probe if we
    # never got a conclusive answer last time.
    method OnReady {args} {
        set Support unknown
        set Apush unknown
        set SealedKnown unknown
        set ApushSure 0
        set HeldForProbe {}
        set WentApush {}
        set Ready 1
        set Acked {}
        set Flying {}
        set Disabling {}
        set Registered {}
        set Dirty {}
        set Filters unknown
        set FSent {}
        $self CancelRetries
        # An anonymous account registers no push (since 1.3.0-rc1): not
        # ready for it, so nothing declared reaches the wire either.
        if {![catch {$client anonymous} anon] && $anon} {
            set Ready 0
            return
        }
        $self Probe
        $self FlushAllTargets
    }

    method OnResumed {args} {
        set Ready 1
        if {$Support eq "unknown" || !$ApushSure} { $self Probe }
        # Existing registrations remain valid across a resume (the session id
        # they're keyed by is exactly what a resume preserves) -- no need to
        # re-flush. A target declared *during* this resumed session (a new
        # set_target call) still gets sent immediately by set_target itself.
        # The mute lists are another matter: a mute, an unmute or a timed
        # mute's end while the stream was down went nowhere (MuteFire waits
        # for ready), so they are checked again here; unchanged lists send
        # nothing.
        $self MuteChanged
        # Declared or removed while the stream was down, or an enable lost
        # with it: sent now, the rest is registered as it was.
        set dirty $Dirty
        set Dirty {}
        if {$Support eq "unsupported"} return
        $self EnableAfter [$self FlushRemoved] [dict keys $dirty]
        foreach key [dict keys $dirty] {
            if {[dict exists $Targets $key]} { $self SendTarget $key [dict get $Targets $key] }
        }
        set now [tacky::clock milliseconds]
        dict for {key target} $Targets {
            if {[dict exists $Flying $key] || ![dict exists $Acked $key]
                    || abs($now - [dict getdef $EnabledAt $key 0]) < $RENEW_MS} continue
            $self SendTarget $key $target
        }
    }

    method Probe {args} {
        ::tacky::disco::ask $client [jid bare [$client cget -jid]] [mymethod OnDiscoResult] {*}$args
    }

    method ProbeAgain {} {
        set ProbeTimer ""
        if {$Ready} { $self Probe -fresh 1 }
    }

    # The account does not name XEP-0357 (§5 has a client look there):
    # MongooseIM's mod_event_pusher names it on the server's own address
    # alone and takes the enable all the same, so the server is asked too
    # before push is unsupported. Until it answers, what is known stays.
    method ProbeServer {} {
        ::tacky::disco::ask $client [jid domain [$client cget -jid]] [mymethod OnServerDisco]
    }

    method OnServerDisco {stanza} {
        if {![$self Up]} return
        if {[xsearch $stanza -get @type] ne "result"} {
            set condition [dict get [stanza_error $stanza] condition]
            if {$condition in {feature-not-implemented service-unavailable item-not-found}} {
                set Support unsupported
            }
            return
        }
        set vars {}
        xsearch $stanza query feature -script f { lappend vars [xsearch $f -get @var] }
        set Support [expr {$NS in $vars ? "supported" : "unsupported"}]
    }

    method OnDiscoResult {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            # Only a positive "no such feature" answer downgrades us to
            # unsupported; a timeout or an unrelated error leaves the next
            # enable/disable free to try anyway (axc_push_probe_complete).
            set condition [dict get [stanza_error $stanza] condition]
            if {$condition in {feature-not-implemented service-unavailable item-not-found}} {
                $self ProbeServer
            }
            if {![$self Up] || $ApushSure} return
            # The apush fields stay on the device without a positive answer.
            # A refusal is one; a timeout or the server's own trouble is
            # not, so the account is asked once more.
            set ApushSure [Definitive $stanza]
            if {!$ApushSure && !$Reasked} {
                set Reasked 1
                set ProbeTimer [tacky::clock after [lindex $RetryDelaysMs 0] [mymethod ProbeAgain]]
            }
            $self ApushKnown 0
            return
        }
        set found 0
        set filters 0
        set apush 0
        set sealed 0
        xsearch $stanza query feature -script f {
            set var_ [xsearch $f -get @var]
            if {$var_ eq $NS} { set found 1 }
            if {$var_ eq $FILTER_MUTED} { set filters 1 }
            if {$var_ eq $APUSH_FEATURE} { set apush 1 }
            if {$var_ eq $SEALED_FEATURE} { set sealed 1 }
        }
        if {$found} { set Support supported } else { $self ProbeServer }
        set Filters $filters
        set ApushSure 1
        set SealedKnown $sealed
        $self ApushKnown $apush
        # A target enabled before the answer goes again with the muted
        # chats, when there are any to add (FiltersChanged).
        if {$Filters && $Ready && $Support ne "unsupported"} { $self FiltersChanged }
    }

    # The account's server said whether it runs a mod_apush: the public
    # targets held for it go now, and one that went on another answer (none
    # had come yet) goes again. The mute lists are looked at too: a look
    # before the answer found no target that takes them.
    method ApushKnown {apush} {
        set Apush $apush
        set held $HeldForProbe
        set HeldForProbe {}
        if {!$Ready || $Support eq "unsupported"} return
        if {$ApushSure} {
            dict for {key went} $WentApush {
                if {$went != $apush && $key ni $held} { lappend held $key }
            }
        }
        foreach key $held {
            if {[dict exists $Targets $key]} { $self SendTarget $key [dict get $Targets $key] }
        }
        if {$apush} { $self MuteChanged }
    }

    tackymethod supported {args} { return $Support }

    # XEP-0357 on the account apart from our own App Servers on its server
    # (the module doc).
    tackymethod support {args} {
        set services {}
        catch {set services [$client search services]}
        set tacky {}
        foreach s $services {
            if {[catch {dict get $s jid} sjid]} continue
            set f [lsearch -all -inline -glob [dict getdef $s features {}] https://ns.another.im/push/*]
            if {[llength $f]} { lappend tacky [dict create jid $sjid features $f] }
        }
        dict create standard $Support tacky $tacky apush [expr {$Apush eq "1"}]
    }

    # ---- envelope encryption ----------------------------------------------
    #
    # The math (X25519, HKDF-SHA256, AES-256-GCM) is tackycrypto's box; this
    # keeps the one piece of state a wrapper cannot avoid owning: the private
    # key has to live between sessions, or every restart would need every
    # push target registered again. keypair.tcl makes and keeps the pair,
    # as it does the drafts key (chatsync.tcl) under its own rows.

    method EnsureEncryptionKeypair {} {
        if {$EncPriv ne ""} { return }
        lassign [::xmpp::client::keypair::ensure $client $STORE_MODULE \
            $STORE_KEY_PRIV $STORE_KEY_PUB] EncPriv EncPub
    }

    # The value to register as apushEncryptionPublicKey (base64);
    # registering it is the caller's decision, as pushModule is.
    method encryption_public_key_base64 {args} {
        $self EnsureEncryptionKeypair
        return [binary encode base64 $EncPub]
    }

    # Opens one apushEncrypted envelope: the summary as a dict. A Tcl error
    # (-errorcode {TACKY tacky::crypto ...}) when it does not open, unchanged
    # from tackycrypto's; one whose plaintext is not a JSON object is
    # {TACKY push SUMMARY}.
    method decryptEnvelope {envelope} {
        $self EnsureEncryptionKeypair
        set text [encoding convertfrom utf-8 \
            [tacky::crypto::box_open $ENVELOPE_LABEL $EncPriv $envelope]]
        if {[catch {::tacky::core::json::parse $text} summary] || [catch {dict size $summary}]
                || ![dict exists $summary kind]} {
            return -code error -errorcode {TACKY push SUMMARY} \
                "push: the envelope's summary is not a JSON object with a kind"
        }
        # The one wake for the mentions-only rooms whose messages the server
        # cannot read (-sealedMentions): only the message says; which room, only when its sender says
        # that somebody is named there (`any`), and passed on as it came.
        if {[dict getdef $summary kind ""] eq "sealed"} { dict set summary fetch true }
        return $summary
    }

    # The wire's decryptEnvelope: -envelope is the raw envelope (base64 on
    # the wire, tacky::core::wire's argument table decodes it).
    tackymethod decrypt_envelope {args} {
        if {![dict exists $args -envelope] || [dict get $args -envelope] eq ""} {
            error "push decrypt_envelope: -envelope is required"
        }
        return [$self decryptEnvelope [dict get $args -envelope]]
    }

    # A caller racing the probe is not made to wait for it (axc's "enable
    # does not wait for background probe"): only a *confirmed* unsupported
    # blocks the request locally; "unknown" still goes out on the wire.
    # -node is required (XEP-0357 §5: the enable names the node the App
    # Server handed out); before 0.18 one without it went out node-less.
    method enable {args} {
        array set opts [list -serviceJid "" -node $UNSET -options {} -command "" -onerror ""]
        array set opts $args
        set opts(-onerror) [tacky_onerror $client push enable $opts(-command) $opts(-onerror)]
        if {$opts(-node) eq $UNSET} { error "push enable: -node is required" }
        set err [$self ValidateJidNode $opts(-serviceJid) $opts(-node)]
        if {$err eq ""} {
            set err [$self ValidateOptions $opts(-options)]
        }
        if {$err ne ""} { error "push enable: $err" }
        if {$Support eq "unsupported"} {
            if {$opts(-onerror) ne ""} { {*}$opts(-onerror) "Push not supported by server" }
            return
        }
        $self SendEnable $opts(-serviceJid) $opts(-node) $opts(-options) \
            [mymethod OnOperationResult $opts(-command) $opts(-onerror)]
    }

    method disable {args} {
        array set opts [list -serviceJid "" -node $UNSET -command "" -onerror ""]
        array set opts $args
        set opts(-onerror) [tacky_onerror $client push disable $opts(-command) $opts(-onerror)]
        set err [$self ValidateJidNode $opts(-serviceJid) $opts(-node)]
        if {$err ne ""} { error "push disable: $err" }
        if {$Support eq "unsupported"} {
            if {$opts(-onerror) ne ""} { {*}$opts(-onerror) "Push not supported by server" }
            return
        }
        $self SendDisable $opts(-serviceJid) $opts(-node) \
            [mymethod OnOperationResult $opts(-command) $opts(-onerror)]
        if {$Ready} { $self EnableAfter 1 }
    }

    # Shared wire-building for enable, used by both the imperative `enable`
    # method and the declarative target-flush path below. $command is called
    # with the response stanza, same shape as `iq request -command`.
    # An apush target's enable also carries the mute lists ($lists as
    # MuteLists answers them, worked out here when not given).
    # FILTERS, the muted chats for the tigase filters (FilterLists), go as
    # <muted/>'s items.
    method SendEnable {serviceJid node optList command {lists ""} {filters ""}} {
        set attrs [list -ns $NS -jid [jid norm $serviceJid]]
        if {$node ne $UNSET} { lappend attrs -node $node }
        set multi {}
        if {[IsApush $optList]} {
            if {$lists eq ""} { set lists [$self MuteLists] }
            foreach var_ $MUTE_FIELDS key {muted mentions quiet} {
                set vals [dict getdef $lists $key {}]
                if {[llength $vals]} { lappend multi $var_ $vals }
            }
            # muc_legacy_mentions on: the server counts our nick in a room's
            # text as a mention too (apushNickMentions, libtacky#55).
            if {[dict getdef $lists nick 0]} { lappend optList $NICK_FIELD 1 }
            if {[dict getdef $lists wake 0]} { lappend optList $SEALED_FIELD 1 }
        }
        set payload [j enable {*}$attrs {
            if {[llength $optList] > 0 || [llength $multi] > 0} {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden {
                        j value -body $PUBLISH_OPTIONS_NS
                    }
                    foreach {var_ val_} $optList {
                        j field -var $var_ { j value -body $val_ }
                    }
                    foreach {var_ vals_} $multi {
                        j field -var $var_ -type list-multi {
                            foreach v_ $vals_ { j value -body $v_ }
                        }
                    }
                }
            }
            if {[llength $filters]} {
                j muted -ns $FILTER_MUTED {
                    foreach f_ $filters { j item -jid $f_ }
                }
            }
        }]
        $client iq request -type set \
            -to [jid bare [$client cget -jid]] \
            -payload $payload \
            -command $command
    }

    method SendDisable {serviceJid node command} {
        set attrs [list -ns $NS -jid [jid norm $serviceJid]]
        if {$node ne $UNSET} { lappend attrs -node $node }
        $client iq request -type set \
            -to [jid bare [$client cget -jid]] \
            -payload [j disable {*}$attrs] \
            -command $command
    }

    # The account is being disabled (tacky_client disable): every declared
    # target is disabled on the server while the stream is still up, and DONE runs
    # once the server has answered them all or after TIMEOUT_MS, whichever
    # comes first -- at once when there is no session, no target, or no
    # push support. The targets stay declared (and persisted): the next
    # fresh <Ready> enables them again, as it always does. Only the
    # server's registration goes; the device's token is the host's and is
    # not touched.
    variable Unregistering {}

    method Unregister {timeout_ms done} {
        if {!$Ready || $Support eq "unsupported" || [dict size $Targets] == 0} {
            {*}$done
            return
        }
        set tok [incr UnregisterSeq]
        set timer [tacky::clock after $timeout_ms [mymethod UnregisterDone $tok]]
        dict set Unregistering $tok [dict create left [dict size $Targets] done $done timer $timer]
        dict for {key target} $Targets {
            $self SendDisable [dict get $target serviceJid] [dict get $target node] \
                [mymethod UnregisterAnswered $tok]
        }
    }
    variable UnregisterSeq 0

    # The account is being removed (account remove, M5): every declared
    # target's disable goes out now, best effort, ahead of the stream's
    # close, which follows on the same stream, so the server reads them
    # first; no answer is waited for, the account's store goes next.
    # Nothing when no session is up: the device's token is the host's to
    # drop then.
    method DisableNow {} {
        if {!$Ready || $Support eq "unsupported"} return
        $self FlushRemoved
        dict for {key target} $Targets {
            $self SendDisable [dict get $target serviceJid] [dict get $target node] list
        }
    }

    method UnregisterAnswered {tok args} {
        if {![dict exists $Unregistering $tok]} return
        set left [expr {[dict get $Unregistering $tok left] - 1}]
        dict set Unregistering $tok left $left
        if {$left <= 0} { $self UnregisterDone $tok }
    }

    method UnregisterDone {tok} {
        if {![dict exists $Unregistering $tok]} return
        set u [dict get $Unregistering $tok]
        dict unset Unregistering $tok
        tacky::clock after cancel [dict get $u timer]
        # What the mute lists last went with is no longer on the server.
        set Sent [dict create]
        set Pending [dict create]
        {*}[dict get $u done]
    }

    # ---- declarative multi-target registration (ROADMAP #13) --------------

    method TargetKey {serviceJid node} {
        return "$serviceJid\x1f$node"
    }

    method PersistTargets {} {
        if {$Tier ne "call"} {
            [$client store] commit [list \
                [::tacky::core::storage::op_module_put_text \
                    [$client account_id] $STORE_MODULE $STORE_KEY $Targets] \
                [::tacky::core::storage::op_module_put_text \
                    [$client account_id] $STORE_MODULE $STORE_KEY_REMOVED $Removed]]
        }
        $self WriteCallCopy
    }

    # The construction's read of accounts.db's copy (the constructor says
    # why): taken where it is, written out from the .aps where it is not.
    method AdoptCallCopy {} {
        lassign [::tacky::callinbox::client_store $client] cs acc
        if {$cs eq ""} return
        if {$Tier ne "call"} {
            catch {set KeptLists [$cs module_get_text $acc $STORE_MODULE $CALL_KEY_LISTS]}
        }
        set copy ""
        if {[catch {$cs module_get_text $acc $STORE_MODULE $CALL_KEY} copy]} {
            jlog warn "push: the call tier's copy of the targets was not read: $copy"
            return
        }
        if {[llength $copy] == 3 && [lindex $copy 0] eq "1"
                && ![catch {dict size [lindex $copy 1]}]
                && ![catch {dict size [lindex $copy 2]}]} {
            lassign $copy _ targets removed
            if {$targets eq $Targets && $removed eq $Removed} return
            set Targets $targets
            set Removed $removed
            if {$Tier ne "call"} { $self PersistTargets }
            return
        }
        if {$Tier ne "call"} { $self WriteCallCopy }
    }

    method WriteCallCopy {} {
        lassign [::tacky::callinbox::client_store $client] cs acc
        if {$cs eq ""} return
        if {[catch {
            $cs commit [list [::tacky::core::storage::op_module_put_text \
                $acc $STORE_MODULE $CALL_KEY [list 1 $Targets $Removed]]]
        } err]} {
            jlog warn "push: the call tier's copy of the targets was not written: $err"
        }
    }

    # The mute lists the full tier last worked out, for the call tier
    # (the constructor says why): written when they change while a target
    # takes them, cleared when none does. Judged by the target alone: what
    # the account's server names is not known while the stream is down, so
    # lists kept for its tigase filters stay until it answers.
    variable KeptLists ""
    method KeepLists {lists} {
        set want ""
        set filters [expr {$Filters eq "1" || ($Filters eq "unknown" && $KeptLists ne "")}]
        dict for {key target} $Targets {
            if {[MayTakeLists $target] || ($filters && [MayTakeFilters $target])} {
                set want $lists
                break
            }
        }
        if {$want eq $KeptLists} return
        lassign [::tacky::callinbox::client_store $client] cs acc
        if {$cs eq ""} return
        if {[catch {
            $cs commit [list [::tacky::core::storage::op_module_put_text \
                $acc $STORE_MODULE $CALL_KEY_LISTS $want]]
        } err]} {
            jlog warn "push: the mute lists were not kept for the call tier: $err"
            return
        }
        set KeptLists $want
    }

    # The call tier's mute lists: those the full tier kept, else none.
    method CallTierLists {} {
        set lists ""
        lassign [::tacky::callinbox::client_store $client] cs acc
        if {$cs ne ""} {
            catch {set lists [$cs module_get_text $acc $STORE_MODULE $CALL_KEY_LISTS]}
        }
        if {[catch {dict get $lists muted}] || [catch {dict get $lists mentions}]} {
            return [dict create muted {} mentions {} quiet {}]
        }
        return [dict create muted [dict get $lists muted] mentions [dict get $lists mentions] \
            quiet [dict getdef $lists quiet {}] nick [dict getdef $lists nick 0] \
            flag [dict getdef $lists flag 0]]
    }

    # Declares a target this device wants registered, persistently. Sends its
    # enable right away if the session is up (whether this session started
    # fresh or resumed -- either way it is *a* live, single c2s session, which
    # is all correlation with any co-declared target requires); every
    # declared target is additionally re-sent together on every future fresh
    # <Ready>, so a sibling target declared later (or after a reconnect this
    # target's own enable narrowly missed) always ends up correlated with
    # this one once a session comes up. -node is required here (unlike the
    # imperative `enable`): a declared target names one specific device
    # registration, never "every node for this service". A tackymethod: a
    # host that sends it with a token (the browser client awaits it) is
    # answered once the target is persisted, with "".
    tackymethod set_target {args} {
        $client RefuseAnonymous "register for push"
        array set opts [list -serviceJid "" -node $UNSET -options {} -muteLists 1 -replaces "" \
            -sealedMentions 0]
        array set opts $args
        if {$opts(-node) eq $UNSET || $opts(-node) eq ""} {
            error "push set_target: -node is required"
        }
        foreach o {-muteLists -sealedMentions} {
            if {![string is boolean -strict $opts($o)]} { error "push set_target: $o must be a boolean" }
        }
        set err [$self ValidateJidNode $opts(-serviceJid) $opts(-node)]
        if {$err eq ""} {
            set err [$self ValidateOptions $opts(-options)]
        }
        if {$err ne ""} { error "push set_target: $err" }

        $self Declare [WithSealed [dict create \
            serviceJid $opts(-serviceJid) node $opts(-node) options $opts(-options) \
            muteLists [expr {$opts(-muteLists) ? 1 : 0}]] $opts(-sealedMentions)]
        $self Replaced $opts(-serviceJid) $opts(-node) $opts(-replaces)
        return
    }

    # TARGET with the host's -sealedMentions: named only when it is on, so
    # that a target stored before the option existed is still the same one.
    proc WithSealed {target on} {
        if {[string is true -strict $on]} { dict set target sealedMentions 1 }
        return $target
    }

    # LISTS (MuteLists) as TARGET's enable carries them: for one that asked
    # for sealed mentions the flag (`wake`), where the server knows it
    # (`flag`). The wake is an envelope, so for a target with a key; and with
    # muc_legacy_mentions on (`nick`) our nick in the words is a mention,
    # which a sender's <mention any='0'/> does not speak of.
    proc ListsFor {target lists} {
        set flag [dict getdef $lists flag 0]
        dict unset lists flag
        set opts [concat [dict get $target options] [dict getdef $target apushOptions {}]]
        if {$flag && [dict getdef $target sealedMentions 0] && ![dict getdef $lists nick 0]
                && [dict getdef $opts apushEncryptionPublicKey ""] ne ""} {
            dict set lists wake 1
        }
        return $lists
    }

    # The target declared (set_target, set_public_target): stored, and its
    # enable sent now when a session is up -- unless it is the one stored
    # and not pending removal, and the server took it this session, or is
    # yet to answer it, with the lists as they are.
    method Declare {target} {
        set key [$self TargetKey [dict get $target serviceJid] [dict get $target node]]
        if {[dict getdef $Targets $key ""] eq $target && ![dict exists $Removed $key]} {
            foreach {had lists} [list [dict getdef $Acked $key ""] $Sent \
                    [lindex [dict getdef $Flying $key ""] 1] $Pending] {
                if {$had eq $target && (![$self WantsLists $target]
                        || [dict getdef $lists $key ""] eq [ListsFor $target [$self MuteLists]])} return
            }
        }
        if {[dict exists $Removed $key]} { $self CancelRetry $key }
        dict set Targets $key $target
        dict unset Removed $key
        dict unset Disabling $key
        $self PersistTargets
        if {$Ready && $Support ne "unsupported"} {
            $self SendTarget $key [dict get $Targets $key]
        } elseif {!$Ready} {
            dict set Dirty $key 1
        }
    }

    # -replaces OLD (M12): the target at the same service under the old
    # node (a rotated token, a new endpoint) goes once the new one is
    # declared, as remove_target takes it.
    method Replaced {serviceJid node old} {
        if {$old eq "" || $old eq $node} return
        $self remove_target -serviceJid $serviceJid -node $old
    }

    # A target at a public App Server (the module doc): the registration
    # command first, its secret into the target's publish-options.
    method set_public_target {args} {
        $client RefuseAnonymous "register for push"
        array set opts [list -serviceJid "" -node $UNSET -module "" -tag "" -options {} \
            -muteLists 1 -sealedMentions 0 -replaces "" -command "" -onerror ""]
        array set opts $args
        set opts(-onerror) [tacky_onerror $client push set_public_target $opts(-command) $opts(-onerror)]
        if {$opts(-node) eq $UNSET || $opts(-node) eq ""} {
            error "push set_public_target: -node is required"
        }
        set err [$self ValidateJidNode $opts(-serviceJid) $opts(-node)]
        if {$err eq "" && $opts(-module) eq ""} { set err "-module is required" }
        # What apushd takes as a tag (its own rule): asked here, before the round trip.
        if {$err eq "" && ![regexp {^[A-Za-z0-9_-]{0,64}$} $opts(-tag)]} {
            set err "-tag must be at most 64 of A-Z a-z 0-9 - _"
        }
        if {$err eq "" && ([catch {dict size $opts(-options)}]
                || [llength [lmap k [dict keys $opts(-options)] {
                    if {$k in $PUBLIC_APUSH_FIELDS} continue; set k }]])} {
            set err "-options takes [join $PUBLIC_APUSH_FIELDS {, }] only"
        }
        if {$err eq "" && ![string is boolean -strict $opts(-muteLists)]} {
            set err "-muteLists must be a boolean"
        }
        if {$err eq "" && ![string is boolean -strict $opts(-sealedMentions)]} {
            set err "-sealedMentions must be a boolean"
        }
        if {$err ne ""} { error "push set_public_target: $err" }
        if {$Support eq "unsupported"} {
            if {$opts(-onerror) ne ""} {
                {*}$opts(-onerror) "The account's server does not support XEP-0357 push"
            }
            return
        }
        # Registered this session (a resume included) with the same module
        # and tag, and still declared: nothing to ask again (TL5; apushd
        # takes ten registrations an hour), other -options, -muteLists or
        # -sealedMentions go
        # with the secret it has. A fresh session asks again, so a rotated
        # key heals there.
        set key [$self TargetKey $opts(-serviceJid) $opts(-node)]
        if {[dict exists $Registered $key] && [dict get $Registered $key] eq [list $opts(-module) $opts(-tag)]
                && [dict exists $Targets $key] && [dict getdef [dict get $Targets $key] public 0]} {
            $self DeclarePublic $opts(-serviceJid) $opts(-node) [dict get $Targets $key options] \
                $opts(-options) [expr {!!$opts(-muteLists)}] [expr {!!$opts(-sealedMentions)}]
            $self Replaced $opts(-serviceJid) $opts(-node) $opts(-replaces)
            if {$opts(-command) ne ""} { {*}$opts(-command) {} }
            return
        }
        set values [list push-module $opts(-module) node $opts(-node)]
        if {$opts(-tag) ne ""} { lappend values tag $opts(-tag) }
        set seq [incr SendSeq]
        dict set Registering $seq [list [dict getdef $Gone $key 0] $opts(-serviceJid) $opts(-node) \
            $opts(-module) $opts(-tag) $opts(-options) [expr {!!$opts(-muteLists)}] \
            $opts(-replaces) $opts(-command) $opts(-onerror) [expr {!!$opts(-sealedMentions)}]]
        $client iq request -type set -to $opts(-serviceJid) \
            -payload [j command -ns $NS_COMMANDS -node $REGISTER_NODE -action execute {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden { j value -body $REGISTER_NODE }
                    foreach {var_ val_} $values {
                        j field -var $var_ { j value -body $val_ }
                    }
                }
            }] \
            -command [mymethod OnPublicRegistered $seq]
    }

    method OnPublicRegistered {seq stanza} {
        lassign [dict get $Registering $seq] gone serviceJid node module tag apushOptions \
            muteLists replaces command onerror sealed
        dict unset Registering $seq
        set key [$self TargetKey $serviceJid $node]
        # Removed since it was asked: nothing to declare or to tell, and a
        # secret that came is dropped with the answer.
        if {[dict getdef $Gone $key 0] != $gone} {
            if {$onerror ne ""} { {*}$onerror "The target was removed before the push service answered" }
            return
        }
        set secret ""
        if {[xsearch $stanza -get @type] eq "result"} {
            xsearch $stanza command x field -script f {
                if {[xsearch $f -get @var] eq "secret"} { set secret [xsearch $f value -get body] }
            }
            set why "The push service answered no secret"
            set reason $why
            set condition unknown
            set definitive 1
        } else {
            # The condition said beside the text: a host tells a rate limit
            # (resource-constraint) from a refusal (forbidden).
            set why [stanza_error_text $stanza -or "The push service refused the registration"]
            set reason $why
            set condition [dict get [stanza_error $stanza] condition]
            if {$condition ne "unknown"} { append why " ($condition)" }
            set definitive [Definitive $stanza]
        }
        if {$secret eq ""} {
            # Told to the host whatever stands (H9): the registration it
            # asked for did not happen. The host asked; nothing here asks
            # again. With the stream down nobody refused anything.
            if {[$self Up]} {
                $self Tell $key $serviceJid 1 register $condition $reason $definitive 0
            }
            # The same target declared before keeps its secret: a refusal
            # (a rate limit, the service away) does not undo a registration
            # that stands.
            if {[dict exists $Targets $key]} {
                set had [dict get $Targets $key]
                set hadOpts [dict get $had options]
                if {[dict getdef $had public 0] && [dict getdef $hadOpts pushModule ""] eq $module
                        && [dict getdef $hadOpts apushTag ""] eq $tag} {
                    jlog warn "push: public registration not renewed, the declared one stands" \
                        -service $serviceJid -reason $why
                    # what stands is registered this session as far as
                    # asking again goes; the options are the host's new
                    # ones, and the refusal is over once the server has
                    # the enable
                    if {$Ready} { dict set Registered $key [list $module $tag] }
                    $self DeclarePublic $serviceJid $node $hadOpts $apushOptions $muteLists $sealed
                    if {[dict getdef $Acked $key ""] eq [dict get $Targets $key]} {
                        $self TellAccepted $key
                    }
                    $self Replaced $serviceJid $node $replaces
                    if {$command ne ""} { {*}$command {} }
                    return
                }
            }
            if {$onerror ne ""} { {*}$onerror $why }
            return
        }
        set form [list pushModule $module secret $secret]
        if {$tag ne ""} { lappend form apushTag $tag }
        if {$Ready} { dict set Registered $key [list $module $tag] }
        $self DeclarePublic $serviceJid $node $form $apushOptions $muteLists $sealed
        $self Replaced $serviceJid $node $replaces
        if {$command ne ""} { {*}$command {} }
    }

    # The public target with FORM as its enable's own fields. The apush
    # fields, for an account server with a mod_apush only (SendTarget), are
    # kept apart from them; muteLists is the host's word on both the lists
    # and the tigase filters.
    method DeclarePublic {serviceJid node form apushOptions muteLists {sealed 0}} {
        set target [dict create serviceJid $serviceJid node $node options $form \
            muteLists $muteLists public 1]
        if {[dict size $apushOptions]} { dict set target apushOptions $apushOptions }
        $self Declare [WithSealed $target $sealed]
    }

    method remove_target {args} {
        array set opts [list -serviceJid "" -node $UNSET]
        array set opts $args
        set err [$self ValidateJidNode $opts(-serviceJid) $opts(-node)]
        if {$err ne ""} { error "push remove_target: $err" }

        set key [$self TargetKey $opts(-serviceJid) $opts(-node)]
        dict incr Gone $key
        if {![dict exists $Targets $key]} { return }
        dict unset Targets $key
        dict unset Sent $key
        dict unset Pending $key
        dict unset Acked $key
        dict unset Registered $key
        dict unset Dirty $key
        dict unset FSent $key
        dict unset EnabledAt $key
        dict unset Told $key
        dict unset Flying $key
        dict unset WentApush $key
        $self CancelRetry $key
        # Pending removal until the server answers the disable (TL1): one
        # the stream lost goes again when it is back.
        dict set Removed $key [dict create \
            serviceJid $opts(-serviceJid) node $opts(-node)]
        $self PersistTargets
        dict unset Disabling $key
        if {$Ready && $Support ne "unsupported"} { $self EnableAfter [$self FlushRemoved] }
    }

    # N disables just went out on a session whose other targets are enabled:
    # those are enabled again behind them. ejabberd's mod_push keeps one flag
    # a session, and any disable, of another node too, takes it away: a phone
    # whose token had changed was woken for nothing more until its next fresh
    # session (seen on 26.12, 2026-12-25). A target that is not enabled, or
    # waits for its retry, goes when its turn comes; SKIP are sent by the
    # caller.
    method EnableAfter {n {skip {}}} {
        if {!$n} return
        dict for {key target} $Targets {
            if {$key in $skip || (![dict exists $Acked $key] && ![dict exists $Flying $key])} continue
            $self SendTarget $key $target
        }
    }

    # The disable of every target removed, but one still to be answered; how
    # many went.
    method FlushRemoved {} {
        set n 0
        dict for {key target} $Removed {
            if {[dict exists $Disabling $key]} continue
            incr n
            $self Resent $key
            dict set Disabling $key [incr SendSeq]
            $self SendDisable [dict get $target serviceJid] [dict get $target node] \
                [mymethod OnRemovalFlushResult $SendSeq]
        }
        return $n
    }

    method targets {args} { return [dict values $Targets] }

    # The declared targets with what became of them (the module doc). The
    # node is the host's own word back; log lines and traces blank it.
    tackymethod target_states {args} {
        set out {}
        dict for {key target} $Targets {
            set row [dict create serviceJid [dict get $target serviceJid] \
                node [dict get $target node] public [dict getdef $target public 0] \
                sealedMentions [expr {[dict getdef $Acked $key ""] eq $target
                    && [dict getdef [dict getdef $Sent $key {}] wake 0]}]]
            if {[dict getdef $Acked $key ""] eq $target} {
                dict set row state registered
            } elseif {[dict exists $Told $key]} {
                dict set row state refused
                set row [dict merge $row [dict get $Told $key]]
            } else {
                dict set row state pending
            }
            lappend out $row
        }
        return $out
    }

    # Fired on every fresh <Ready>: every declared target goes out again, in
    # one batch, so no target is ever left correlated to a session that no
    # longer exists. Skipped entirely once the server has confirmed it has no
    # push support at all -- same local short-circuit as enable/set_target.
    method FlushAllTargets {} {
        set Dirty {}
        if {$Support eq "unsupported"} { return }
        $self FlushRemoved
        set lists ""
        dict for {key target} $Targets {
            if {$lists eq "" && [$self WantsLists $target]} {
                set lists [$self MuteLists]
            }
            $self SendTarget $key $target $lists
        }
    }

    # One declared target's enable, remembering which mute lists it went
    # with until the server answers (OnTargetFlushResult).
    method SendTarget {key target {lists ""}} {
        # Being disabled (Unregister): nothing is enabled again meanwhile.
        if {[dict size $Unregistering]} return
        set optList [dict get $target options]
        if {[dict exists $target apushOptions]} {
            # A public target's apush fields go to an account server with a
            # mod_apush only, so its enable waits for the account's answer.
            if {$Apush eq "unknown"} {
                if {$key ni $HeldForProbe} { lappend HeldForProbe $key }
                return
            }
            if {$Apush} { lappend optList {*}[dict get $target apushOptions] }
            dict set WentApush $key $Apush
        } else {
            dict unset WentApush $key
        }
        $self Resent $key
        dict unset Pending $key
        set filters ""
        set given $lists
        if {[$self WantsLists $target]} {
            if {$lists eq ""} { set lists [$self MuteLists] }
            set lists [ListsFor $target $lists]
            dict set Pending $key $lists
        } elseif {[IsApush $optList]} {
            # Declined (-muteLists 0) or a public target: empty lists, so
            # neither field goes out.
            set lists [dict create muted {} mentions {} quiet {}]
        }
        if {[$self WantsFilters $target]} {
            set filters [$self FilterLists $given]
            dict set FSent $key $filters
        }
        dict set Flying $key [list [incr SendSeq] $target $lists]
        $self SendEnable [dict get $target serviceJid] [dict get $target node] \
            $optList [mymethod OnTargetFlushResult $SendSeq] $lists $filters
    }

    # ---- the tigase push filters (Ph-lt) ------------------------------------
    #
    # Where the account's server names tigase:push:filter:muted:0, a
    # target that does not take our mute lists (a public one, or another
    # App Server's, unless the host declined with -muteLists 0) carries the
    # chats muted without an end as <muted/>'s items: the server then drops their pushes,
    # rooms' included (it matches the sender's bare JID, a room's message
    # being the room's), instead of waking the device for a chat it will
    # not tell of. Nothing else: the module's groupchat rule `mentioned`
    # reads XEP-0372 references only, so a mention by occupant id, by our
    # nick in the text or under OMEMO would be dropped for good, and quiet
    # chats are pushed. The account's own server learns the muted chats,
    # as an apush target's does.
    method WantsFilters {target} {
        expr {$Filters eq "1" && ![$self WantsLists $target] && [MayTakeFilters $target]}
    }

    # Neither an apush target of ours, whose server has the lists' own
    # fields, nor one the host declined them for.
    proc MayTakeFilters {target} {
        expr {[dict getdef $target muteLists 1]
            && ([dict getdef $target public 0] || ![IsApush [dict get $target options]])}
    }

    # The muted chats of LISTS (MuteLists; worked out when "") for the
    # filter, bare JIDs. Not a timed mute ("<jid> <until>"): the filter
    # takes no end, so the server would go on dropping the chat's pushes
    # after it, until this device next connects; the device leaves the
    # pushes of a muted chat out by itself.
    method FilterLists {lists} {
        if {$lists eq "" || ![dict exists $lists muted]} { set lists [$self MuteLists] }
        lmap m [dict get $lists muted] {
            if {[string first " " $m] >= 0} continue
            set m
        }
    }

    # The muted chats moved, or the server named the filters: each filter
    # target whose last enable carried other ones goes again.
    method FiltersChanged {{lists ""}} {
        if {!$Ready || $Support eq "unsupported" || [dict size $Unregistering]} return
        set filters ""
        dict for {key target} $Targets {
            if {![$self WantsFilters $target]} continue
            if {$filters eq ""} { set filters [list [$self FilterLists $lists]] }
            if {[dict getdef $FSent $key {}] eq [lindex $filters 0]} continue
            $self SendTarget $key $target $lists
        }
    }

    # ---- apush mute lists (see the module doc) ------------------------------

    # An apush registration names its module or its envelope key; the mute
    # fields mean nothing to any other push service.
    proc IsApush {optList} {
        expr {[dict exists $optList pushModule]
            || [dict exists $optList apushEncryptionPublicKey]}
    }

    # An apush target that takes the mute lists: all of them unless the host
    # declined (set_target -muteLists 0; a target stored before the option
    # existed has no key and takes them).
    # A public target takes them where the account's server runs a
    # mod_apush (set_public_target -options).
    method WantsLists {target} {
        expr {[MayTakeLists $target] && (![dict getdef $target public 0] || $Apush eq "1")}
    }
    # The same whatever the account's server is.
    proc MayTakeLists {target} {
        expr {[IsApush [dict get $target options]] && [dict getdef $target muteLists 1]
            && (![dict getdef $target public 0] || [dict exists $target apushOptions])}
    }

    # notify <Settings>: remember when a chat became muted, for the cap's
    # order, then let the lists catch up.
    method OnMuteSettings {args} {
        array set opts {-jid "" -muted 0}
        array set opts $args
        set chat $opts(-jid)
        if {$chat ne ""} {
            set muted [expr {$opts(-muted) in {1 true yes on}}]
            set had [dict exists $MutedAt $chat]
            if {$muted && !$had} {
                dict set MutedAt $chat [tacky::clock milliseconds]
            } elseif {!$muted && $had} {
                dict unset MutedAt $chat
            }
            if {$muted != $had} { $self PersistMutedAt }
        }
        $self MuteChanged
        if {$chat ne ""} { tacky::clock after idle [list catch [mymethod MuteLouder $chat]] }
    }

    # CHAT made louder than the server has it goes at once, not after the
    # quiet spell: an app closed right after would leave it silent until the
    # next connect. (At idle, the policy being stored by then.)
    method MuteLouder {chat} {
        if {$MuteTimer eq "" || !$Ready} return
        set bare [jid norm [regsub {\?join$} $chat {}]]
        set had 3
        foreach {key rank} {muted 0 mentions 1 quiet 2} {
            foreach lists [concat [dict values $Sent] [dict values $Pending]] {
                foreach e [dict getdef $lists $key {}] {
                    if {[lindex [split $e " "] 0] eq $bare} { set had [expr {min($had, $rank)}] }
                }
            }
        }
        set now [dict get {none 0 mentions 1 quiet 2 all 3} [dict get [$client notify ownLevel $chat] level]]
        if {$now <= $had} return
        tacky::clock after cancel $MuteTimer
        $self MuteFire
    }

    method PersistMutedAt {} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $STORE_MODULE $STORE_KEY_MUTED_AT $MutedAt]]
    }

    # Anything that may move the lists: one re-check after a quiet spell,
    # however many changes came in it.
    method MuteChanged {args} {
        if {$MuteTimer ne ""} { tacky::clock after cancel $MuteTimer }
        set ms [tacky_setting_get $client push_mute_debounce_ms]
        if {![string is entier -strict $ms] || $ms < 0} { set ms $DefaultMuteDebounceMs }
        set MuteTimer [tacky::clock after $ms [mymethod MuteFire]]
    }

    # The lists moved: every declared apush target is enabled again, in the
    # session it is registered in. Without a session (or push) nothing goes
    # out; the next <Ready> sends every target with the lists as they are.
    method MuteFire {} {
        set MuteTimer ""
        set lists [$self MuteLists]
        # Being disabled (Unregister): nothing is enabled again meanwhile.
        if {!$Ready || $Support eq "unsupported" || [dict size $Unregistering]} return
        set sent 0
        dict for {key target} $Targets {
            if {![$self WantsLists $target]} continue
            set its [ListsFor $target $lists]
            if {[dict getdef $Sent $key ""] eq $its || [dict getdef $Pending $key ""] eq $its} continue
            $self SendTarget $key $target $lists
            incr sent
        }
        $self FiltersChanged $lists
        if {!$sent} return
        # Counts only: the lists are JIDs, personal data.
        jlog debug "push: mute lists changed ([llength [dict get $lists muted]]\
            muted, [llength [dict get $lists mentions]] mentions-only,\
            [llength [dict get $lists quiet]] quiet),\
            $sent apush targets enabled again"
    }

    # {muted {...} mentions {...}}, the two fields' values, from every chat
    # a policy was set for, every bookmarked room and every joined one, at
    # our own level for each (notify ownLevel). A room's XEP-0492 setting
    # may only loosen them (`always` takes the room off): a server that
    # drops a push the client would have let through loses that message's
    # alert for good, while a push the client then reads as muted only
    # fetches the messages. Re-arms the timer for the next
    # mute's end.
    method MuteLists {} {
        if {$Tier eq "call"} { return [$self CallTierLists] }
        set chats {}
        catch {set chats [$client chatsync policyChats]}
        set nicks [dict create]
        if {![catch {$client bookmarks get} rows]} {
            foreach row $rows {
                set room [jid norm [dict get $row jid]]
                lappend chats $room?join
                if {[dict get $row nick] ne ""} { dict set nicks $room [dict get $row nick] }
            }
        }
        if {![catch {$client muc rooms} rooms]} {
            foreach room $rooms { lappend chats $room?join }
        }
        set now [tacky::clock seconds]
        set next ""
        set seen [dict create]
        set muted {}
        set mentions {}
        set quiet {}
        foreach chat $chats {
            set room [string match {*\?join} $chat]
            set bare [regsub {\?join$} $chat {}]
            if {$bare eq "" || [catch {jid valid $bare} ok] || !$ok} continue
            # A room's private chat is room@service/nick: never the room.
            if {[jid resource $bare] ne ""} continue
            set bare [jid norm $bare]
            if {[dict exists $seen $bare]} continue
            dict set seen $bare 1
            if {[catch {$client notify ownLevel $chat} eff]} continue
            # The one way a room's XEP-0492 setting does count: a room nobody
            # set a policy for here whose bookmark says `always` alerts on
            # every message on this device (notify ShouldNotify), so the
            # server must not hold any of them as mentions-only.
            if {$room && [dict get $eff level] ne "all"
                    && ![$client notify HasPolicy $chat]
                    && [$client notify RoomSetting $chat] eq "always"} continue
            set until [dict get $eff until]
            set future [expr {[string is entier -strict $until] && $until > $now}]
            if {$future && ($next eq "" || $until < $next)} { set next $until }
            set at [dict getdef $MutedAt $chat 0]
            switch -- [dict get $eff level] {
                quiet {
                    # Pushed, marked silent unless it mentions us: a room
                    # names our nick there for the server to find one.
                    set nick ""
                    if {$room} {
                        catch {set nick [$client muc my_nick -jid $bare]}
                        if {$nick eq "" && [dict exists $nicks $bare]} {
                            set nick [dict get $nicks $bare]
                        }
                    }
                    lappend quiet [list $at [if {$nick ne ""} {string cat "$bare $nick"} else {string cat $bare}]]
                }
                none {
                    lappend muted [list $at [if {$future} {string cat "$bare $until"} else {string cat $bare}]]
                }
                mentions {
                    if {!$room} continue
                    # The field has no end to give. A room muted for a time,
                    # mentions kept, that is louder after it stays off the
                    # list, and this device leaves its pushes out meanwhile:
                    # on it, the server would go on dropping them after the
                    # end, until this device next connects.
                    if {$future && ![catch {$client notify Standing $chat} after]
                            && $after in {all quiet}} continue
                    set nick ""
                    catch {set nick [$client muc my_nick -jid $bare]}
                    if {$nick eq "" && [dict exists $nicks $bare]} {
                        set nick [dict get $nicks $bare]
                    }
                    # No nick, nothing to match a mention against: the
                    # server pushes the room as it always did.
                    if {$nick eq ""} continue
                    lappend mentions [list $at "$bare $nick"]
                }
            }
        }
        $self ArmUntil $next $now
        set nick 0
        catch {set nick [expr {[tacky_setting_get $client muc_legacy_mentions 0] eq "1"}]}
        set flag $SealedKnown
        if {$flag eq "unknown"} { set flag [dict getdef $KeptLists flag 0] }
        set lists [dict create muted [Latest $muted] mentions [Latest $mentions] quiet [Latest $quiet] \
            nick $nick flag $flag]
        $self KeepLists $lists
        return $lists
    }

    # Latest mutes first (chats never muted here last, by JID: lsort is
    # stable), capped.
    proc Latest {pairs} {
        set pairs [lsort -index 1 $pairs]
        set pairs [lsort -integer -decreasing -index 0 $pairs]
        return [lmap p [lrange $pairs 0 [expr {$MUTE_CAP - 1}]] { lindex $p 1 }]
    }

    # A mute ending changes the lists with no event to say so: look again
    # just after it (at most a day ahead, then look again).
    method ArmUntil {next now} {
        if {$UntilTimer ne ""} { tacky::clock after cancel $UntilTimer; set UntilTimer "" }
        if {$next eq ""} return
        set ms [expr {min(($next - $now) * 1000 + 1000, 86400000)}]
        set UntilTimer [tacky::clock after $ms [mymethod UntilFire]]
    }

    method UntilFire {} {
        set UntilTimer ""
        $self MuteChanged
    }

    # A flush is automatic upkeep, not a caller-initiated request -- nothing
    # to call back to. Logged so a silently-rejected target is at least
    # visible somewhere, same spirit as axc's own push-module logging. Only
    # an enable the server took counts as sent with its mute lists; after a
    # refusal (or a timeout) the target has none, so the next look at the
    # lists sends it again.
    method OnTargetFlushResult {seq stanza} {
        # Not the target's last enable (Flying), or the target is gone.
        set key [KeyOf $Flying 0 $seq]
        if {![dict exists $Targets $key]} return
        lassign [dict get $Flying $key] _ target lists
        dict unset Flying $key
        dict unset Pending $key
        if {[xsearch $stanza -get @type] ne "result"} {
            dict unset Sent $key
            dict unset Acked $key
            dict unset FSent $key
            set serviceJid [dict get $target serviceJid]
            set reason [stanza_error_text $stanza]
            if {![$self Up]} {
                # The stream went with it: sent again when it resumes, and
                # with every target on a fresh session.
                dict set Dirty $key 1
                return
            }
            # Never the node: it is the device's token or endpoint (TL3).
            jlog warn "push: target flush rejected" -service $serviceJid -reason $reason
            # Told, and sent again after a while unless it was refused
            # for good (M6, H9); a fresh session sends it anyway.
            set definitive [Definitive $stanza]
            set delay 0
            if {!$definitive} {
                set delay [$self Backoff $key]
            } else {
                dict unset Retry $key
            }
            $self Tell $key $serviceJid [dict getdef $target public 0] enable \
                [dict get [stanza_error $stanza] condition] $reason $definitive $delay
            return
        }
        set Support supported
        if {$lists ne ""} { dict set Sent $key $lists }
        dict set Acked $key $target
        dict set EnabledAt $key [tacky::clock milliseconds]
        # No timer: SendTarget cancelled it.
        dict unset Retry $key
        $self TellAccepted $key
    }

    # push <Accepted>, when a <Refused> was told for the target.
    method TellAccepted {key} {
        if {![dict exists $Told $key]} return
        dict unset Told $key
        set target [dict get $Targets $key]
        catch {$client emit push <Accepted> -serviceJid [dict get $target serviceJid] \
            -public [dict getdef $target public 0]}
    }

    # The key of TABLE whose value's element I is SEQ, "" when none is.
    proc KeyOf {table i seq} {
        dict for {key v} $table { if {[lindex $v $i] eq $seq} { return $key } }
        return ""
    }

    # Sent again after the next delay of the backoff, answered in ms.
    method Backoff {key} {
        set attempt [lindex [dict getdef $Retry $key {"" 0}] 1]
        set delay [lindex $RetryDelaysMs [expr {min($attempt, [llength $RetryDelaysMs] - 1)}]]
        set seq [incr SendSeq]
        dict set Retry $key [list [tacky::clock after $delay [mymethod RetryFire $seq]] [incr attempt] $seq]
        return $delay
    }

    # Sent now, whatever the backoff was waiting for; the attempts count on
    # until it is answered.
    method Resent {key} {
        if {![dict exists $Retry $key]} return
        lassign [dict get $Retry $key] timer attempt
        tacky::clock after cancel $timer
        dict set Retry $key [list "" $attempt ""]
    }

    method CancelRetry {key} {
        $self Resent $key
        dict unset Retry $key
    }

    # The backoff's time came: the target's enable, or the removed one's
    # disable, again if a session is up.
    method RetryFire {seq} {
        set key [KeyOf $Retry 2 $seq]
        if {$key eq ""} return
        $self Resent $key
        if {!$Ready || $Support eq "unsupported"} return
        if {[dict exists $Targets $key]} {
            $self SendTarget $key [dict get $Targets $key]
        } elseif {[dict exists $Removed $key]} {
            $self EnableAfter [$self FlushRemoved]
        }
    }

    # push <Refused> (H9): a registration or an enable that did not go
    # through, for the host to show; the node never goes with it. RETRYMS
    # is when it is tried again here, 0 never.
    method Tell {key serviceJid public step condition reason definitive retryMs} {
        dict set Told $key [dict create step $step condition $condition reason $reason \
            definitive [expr {!!$definitive}]]
        set retry [expr {$retryMs > 0 ? ($retryMs + 999) / 1000 : 0}]
        catch {$client emit push <Refused> -serviceJid $serviceJid -public [expr {!!$public}] \
            -step $step -condition $condition -reason $reason \
            -definitive [expr {!!$definitive}] -retry $retry}
    }

    # Whether sending the request again would be refused again: an error
    # of type wait, or one of the TRANSIENT conditions (a timeout, the
    # server's own trouble, a rate limit), is not.
    proc Definitive {stanza} {
        if {[xsearch $stanza error -get @type] eq "wait"} { return 0 }
        expr {[dict get [stanza_error $stanza] condition] ni $TRANSIENT}
    }

    # Any answer settles a pending disable: a result, or an error (the
    # server has no such registration, or refuses the request), which a
    # retry on every later session would only repeat. No answer leaves it:
    # one the stream took with it goes at the next resume or <Ready>, one
    # this client gave up as it closed (Up) at the next client's, and one
    # that timed out on a live stream after the enables' backoff.
    method OnRemovalFlushResult {seq stanza} {
        set key [KeyOf $Disabling 0 $seq]
        if {$key eq ""} return
        dict unset Disabling $key
        if {[xsearch $stanza -get @type] ne "result"} {
            if {![$self Up]} return
            if {[dict get [stanza_error $stanza] condition] eq "remote-server-timeout"} {
                $self Backoff $key
                return
            }
            jlog warn "push: disable of a removed target rejected" \
                -service [dict get $Removed $key serviceJid] \
                -reason [stanza_error_text $stanza -or "unknown error"]
        }
        $self CancelRetry $key
        dict unset Removed $key
        $self PersistTargets
    }

    method OnOperationResult {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror ne ""} {
                {*}$onerror [stanza_error_text $stanza -or "Push request failed"]
            }
            return
        }
        # A bare, childless <iq type='result'/> is the only success shape
        # (axc_push_completion_status): anything else is a malformed server,
        # not proof the registration went through.
        if {[llength [dict get $stanza children]] > 0} {
            if {$onerror ne ""} {
                {*}$onerror "Push request failed"
            }
            return
        }
        set Support supported
        # One (empty) result, as every -command takes (blocking.tcl says why).
        if {$command ne ""} { {*}$command {} }
    }

    # -serviceJid non-empty and a valid JID; -node, when given at all, must be
    # non-empty (an explicit "" means "no node", which XEP-0357 does not
    # distinguish from "not given" -- both would silently target the whole
    # service, so refuse it instead of guessing).
    method ValidateJidNode {serviceJid node} {
        if {$serviceJid eq "" || ![jid valid $serviceJid]} {
            return "-serviceJid must be a valid JID"
        }
        if {$node ne $UNSET && $node eq ""} {
            return "-node, if given, must not be empty"
        }
        return ""
    }

    # No FORM_TYPE from the caller (the module always supplies it) and no
    # variable named twice (axc_push_options_validate).
    method ValidateOptions {optList} {
        if {[llength $optList] % 2 != 0} {
            return "-options must be a var/value list"
        }
        set seen {}
        foreach {var_ val_} $optList {
            if {$var_ eq ""} {
                return "-options variable must not be empty"
            }
            if {$var_ eq "FORM_TYPE"} {
                return "-options must not set FORM_TYPE"
            }
            if {$var_ in $MUTE_FIELDS || $var_ in [list $NICK_FIELD $SEALED_FIELD]} {
                return "-options must not set $var_ (the push module fills it)"
            }
            if {$var_ in $SERVER_FIELDS} {
                return "-options must not set $var_ (the server fills it)"
            }
            if {$var_ in $seen} {
                return "-options repeats variable $var_"
            }
            lappend seen $var_
        }
        return ""
    }
}
