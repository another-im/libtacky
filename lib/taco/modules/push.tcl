if 0 {
    taco_push - XEP-0357 Push Notifications, plus a multi-target
    session correlation on top (see ROADMAP-another-tacky.md #13).

    Checks disco#info on our own bare JID on every connect (mirrors
    avatar/vcard's own-bare-JID probe, not blocking's server-domain one: a
    push service is an account-level capability, not a server-wide one -- see
    axc_push_probe). enable/disable are plain IQ round trips; the App Server
    talks to the Push Service directly, this only tells our own server where
    to forward.

    Nothing here knows about `call-push`/`pushModule`/`fpushEncryptionPublicKey`
    by name -- those are just entries in the caller's generic -options, same
    as any other XEP-0004 field. A plain vanilla XEP-0357 server that has
    never heard of them ignores what it doesn't recognise; that's the
    reverse-compat failover the ProtoXEP itself promises, and it falls out of
    not hardcoding any one push service's fields here, not from anything this
    module has to actively do. The one exception is the fpush mute lists
    (below): pushModule and fpushEncryptionPublicKey are read only to tell
    an fpush registration from any other, which alone gets them.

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
        tacky push call_push_supported -acc $acc
            -> unknown|unsupported|supported (urn:xmpp:call-push:0, the
               ProtoXEP feature of the fpush App Server -- soft signal only, see #13)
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
            ?-options {var1 val1 ...}?
            Declares a target this device wants registered, persistently.
            Sends its enable immediately if the session is ready; otherwise
            (and on every future fresh session) it goes out together with
            every other declared target, so two calls to set_target from two
            unrelated OS callbacks (APNs token, then PushKit token, in any
            order, at any time) always end up correlated once a session is
            up. Replaces a prior declaration for the same (serviceJid, node).
        tacky push remove_target -acc $acc -serviceJid $jid -node $n
            Un-declares a target and sends its disable immediately if ready.
        Mute lists (fpush only): an enable for a target whose -options
        carry pushModule or fpushEncryptionPublicKey (an fpush registration;
        both hosts set them) also carries two list-multi fields this module
        fills from the account's own notification policy (notify ownLevel:
        chats mute/unmute, synced over urn:libtacky:mute:0, or a room's
        default of mentions only; a bookmark's XEP-0492 setting only ever
        takes a room off the lists, when it says `always` and nothing here
        set a policy for the room):
        fpushMuted, one "<bare-jid>" or "<bare-jid> <unix-until>" per chat
        muted entirely, and fpushMentionsOnly, one "<room-bare-jid> <nick>"
        per room that alerts on mentions only (our nick there, or the
        bookmark's), each at most 1000 entries, latest mutes first, and
        either one left out when it is empty. A caller may not set them
        itself. When the lists change (a mute, an unmute, a bookmark
        added or changed, a room joined or left, a mute's end passing),
        every declared fpush target is enabled again with the new lists,
        once, after push_mute_debounce_ms (2000) of quiet. Other XEP-0357
        services get none of this.
        What that discloses: the enable's form goes, through our server, to
        the App Server as the publish-options of every push (XEP-0357 §5).
        A room's default level is mentions only, so with no setting of the
        user's at all fpushMentionsOnly names every room bookmarked or
        joined, with our nick in each, and fpushMuted every chat muted: the
        App Server (and the push service operator behind it) learns the
        account's rooms, its nicks there and whom it muted, kept fresh on
        every change. A host that must keep these from it registers no
        fpush target (neither option) or sets those rooms to `all`.
        tacky push targets -acc $acc
            -> declared targets, as a list of {serviceJid ... node ... options ...}
            dicts (introspection/tests).
        tacky push encryption_public_key_base64 -acc $acc
            -> this account's fpushEncryptionPublicKey value (base64),
            generating and persisting the keypair on first call.
        tacky push decrypt_envelope -acc $acc -envelope $bytes
            (the wire form; -envelope is base64 there) -> {kind ns attrs
            fields xml}: kind `form` for an <x jabber:x:data> (fields: each
            var's values, newline-joined), `call` for a <call
            urn:xmpp:call-push:0> (attrs: its attributes), `other` for
            anything else; xml is the plaintext as sent. An envelope that
            does not open is an error.
        $client push decryptEnvelope $envelope
            -> the decrypted `fpushEncrypted` payload, parsed as a node dict
            (an `<x jabber:x:data>` or `<call urn:xmpp:call-push:0>` element,
            per fpush-protocol.ru.md §9.1 -- caller tells them apart by tag,
            same as any other xsearch consumer). Raises a Tcl error
            (-errorcode {ATCL tackycrypto ARG|CRYPTO ...}) on a malformed or
            forged envelope.
}

package require tackycrypto

snit::type taco_push {
    typevariable NS urn:xmpp:push:0
    typevariable NS_CALL_PUSH urn:xmpp:call-push:0
    typevariable PUBLISH_OPTIONS_NS http://jabber.org/protocol/pubsub#publish-options
    typevariable UNSET __push_node_unset__
    typevariable STORE_MODULE push
    typevariable STORE_KEY targets
    typevariable STORE_KEY_REMOVED removed_targets
    typevariable STORE_KEY_PRIV encryption_private_key
    typevariable STORE_KEY_PUB encryption_public_key
    typevariable STORE_KEY_MUTED_AT muted_at
    # The fields the module fills on an fpush target's enable, never the
    # caller's.
    typevariable MUTE_FIELDS {fpushMuted fpushMentionsOnly}
    typevariable MUTE_CAP 1000
    typevariable DefaultMuteDebounceMs 2000

    variable client
    variable Support unknown
    variable CallPushSupport unknown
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
    # This account's fpush envelope-decryption keypair (fpush-protocol.ru.md
    # §9.1), raw 32-byte values. "" until EnsureEncryptionKeypair has run
    # once; generated and persisted on first use, not at construction, since
    # most accounts on most sessions never touch encrypted push at all.
    variable EncPriv ""
    variable EncPub ""
    # Mute lists (fpush targets only, see the module doc). MutedAt: chat ->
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
    variable MuteTimer ""
    variable UntilTimer ""

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set Targets [dict create]
        set stored [[$client store] module_get_text [$client account_id] \
            $STORE_MODULE $STORE_KEY]
        if {$stored ne ""} { set Targets $stored }
        set Removed [dict create]
        set stored [[$client store] module_get_text [$client account_id] \
            $STORE_MODULE $STORE_KEY_REMOVED]
        if {$stored ne ""} { set Removed $stored }
        set MutedAt [dict create]
        set Sent [dict create]
        set Pending [dict create]
        set stored [[$client store] module_get_text [$client account_id] \
            $STORE_MODULE $STORE_KEY_MUTED_AT]
        if {$stored ne "" && ![catch {dict size $stored}]} { set MutedAt $stored }
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self notify:<Settings> [mymethod OnMuteSettings]
        foreach ev {bookmarks:<Changed> muc:<Joined> muc:<NickChanged> muc:<Left>} {
            $client bus subscribe $self $ev [mymethod MuteChanged]
        }
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {after cancel $MuteTimer}
        catch {after cancel $UntilTimer}
    }

    method OnDisconnect {args} {
        set Support unknown
        set CallPushSupport unknown
        set Ready 0
    }

    # Re-probed on every fresh session (the server or its push support could
    # change between sessions). A resume keeps whatever we already learned --
    # same reasoning as axc_push_ready(resumed=true): only re-probe if we
    # never got a conclusive answer last time.
    method OnReady {args} {
        set Support unknown
        set CallPushSupport unknown
        set Ready 1
        $self Probe
        $self FlushAllTargets
    }

    method OnResumed {args} {
        set Ready 1
        if {$Support eq "unknown"} { $self Probe }
        # Existing registrations remain valid across a resume (the session id
        # they're keyed by is exactly what a resume preserves) -- no need to
        # re-flush. A target declared *during* this resumed session (a new
        # set_target call) still gets sent immediately by set_target itself.
    }

    method Probe {} {
        $client iq request -type get \
            -to [jid bare [$client cget -jid]] \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnDiscoResult]
    }

    method OnDiscoResult {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            # Only a positive "no such feature" answer downgrades us to
            # unsupported; a timeout or an unrelated error leaves the next
            # enable/disable free to try anyway (axc_push_probe_complete).
            set condition [dict get [stanza_error $stanza] condition]
            if {$condition in {feature-not-implemented service-unavailable item-not-found}} {
                set Support unsupported
                set CallPushSupport unsupported
            }
            return
        }
        set found 0
        set foundCallPush 0
        xsearch $stanza query feature -script f {
            set var_ [xsearch $f -get @var]
            if {$var_ eq $NS} { set found 1 }
            if {$var_ eq $NS_CALL_PUSH} { set foundCallPush 1 }
        }
        set Support [expr {$found ? "supported" : "unsupported"}]
        set CallPushSupport [expr {$foundCallPush ? "supported" : "unsupported"}]
    }

    tackymethod supported {args} { return $Support }

    # Soft signal only: the account's server advertising
    # urn:xmpp:call-push:0 on our bare JID says it can wake this device for
    # a call (the fpush App Server's extension; its protocol text is
    # the push service's, not in this tree). Its absence is not an
    # error and never blocks set_target/enable -- a target registered with a
    # `call-push` option against a server that doesn't advertise this simply
    # never receives a call push, same as any other unrecognised option on a
    # vanilla XEP-0357 server.
    method call_push_supported {args} { return $CallPushSupport }

    # ---- fpush envelope encryption (ROADMAP #13, fpush-protocol.ru.md §9) --
    #
    # The math (X25519 + HKDF-SHA256 + AES-256-GCM) lives in Rust
    # (the tackycrypto extension, C over libcrypto);
    # this is exactly the thin bytes-in/bytes-out wrapper the module doc
    # promises, plus persisting the one piece of state a wrapper cannot avoid
    # owning -- the private key has to live somewhere between sessions, or
    # every restart would need every push service re-registered. The pair is
    # made and kept by keypair.tcl, which the drafts key (chatsync.tcl) also
    # uses, under its own rows.

    method EnsureEncryptionKeypair {} {
        if {$EncPriv ne ""} { return }
        lassign [::taco::keypair::ensure $client $STORE_MODULE \
            $STORE_KEY_PRIV $STORE_KEY_PUB] EncPriv EncPub
    }

    # The value to register as the `fpushEncryptionPublicKey` -options field
    # (base64, per fpush-protocol.ru.md §9.1) -- registering it is the
    # caller's decision, same as `call-push`/`pushModule`, not this module's.
    method encryption_public_key_base64 {args} {
        $self EnsureEncryptionKeypair
        return [binary encode base64 $EncPub]
    }

    # Decrypts one `fpushEncrypted` envelope and parses the result as XML,
    # the same way an OMEMO SCE envelope is (lib/xmpp/node.tcl's own doc comment):
    # a node dict, ready for xsearch, not a second payload format for the
    # caller to learn. Raises a Tcl error (-errorcode {ATCL tackycrypto ARG|
    # CRYPTO ...}) on a malformed or forged envelope -- unchanged from
    # tackycrypto's own error reporting, not translated into this module's
    # vocabulary, since a caller two frames up can tell nothing apart if it
    # crossed a language boundary the moment it got here.
    method decryptEnvelope {envelope} {
        $self EnsureEncryptionKeypair
        # fpush_decrypt answers the plaintext's UTF-8 bytes; the parser takes
        # characters, so they are decoded first, as omemo.tcl does with an
        # SCE envelope (review 2026-09-29, c M1).
        return [::tacky::xml::parse [encoding convertfrom utf-8 \
            [tackycrypto::fpush_decrypt $EncPriv $envelope]]]
    }

    # The wire's decryptEnvelope: -envelope is the raw envelope (base64 on
    # the wire, tackywire's argument table decodes it), answered with the
    # plaintext's shape (see the module doc) so a host never parses XML.
    tackymethod decrypt_envelope {args} {
        if {![dict exists $args -envelope] || [dict get $args -envelope] eq ""} {
            error "push decrypt_envelope: -envelope is required"
        }
        set node [$self decryptEnvelope [dict get $args -envelope]]
        set ns [dict get $node ns]
        set tag [dict get $node tag]
        set kind other
        set fields [dict create]
        if {$tag eq "x" && $ns eq "jabber:x:data"} {
            set kind form
            foreach f [xsearch $node field] {
                set var [xsearch $f -get @var]
                if {$var eq "" || $var eq "FORM_TYPE"} continue
                dict set fields $var [join [xsearch $f value -gather body] \n]
            }
        } elseif {$tag eq "call" && $ns eq $NS_CALL_PUSH} {
            set kind call
        }
        return [dict create kind $kind ns $ns attrs [dict get $node attrs] \
            fields $fields xml [::tacky::xml::write $node]]
    }

    # A caller racing the probe is not made to wait for it (axc's "enable
    # does not wait for background probe"): only a *confirmed* unsupported
    # blocks the request locally; "unknown" still goes out on the wire.
    # -node is required (XEP-0357 §5: the enable names the node the App
    # Server handed out); before 0.18 one without it went out node-less.
    method enable {args} {
        array set opts [list -serviceJid "" -node $UNSET -options {} -command "" -onerror ""]
        array set opts $args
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
        set err [$self ValidateJidNode $opts(-serviceJid) $opts(-node)]
        if {$err ne ""} { error "push disable: $err" }
        if {$Support eq "unsupported"} {
            if {$opts(-onerror) ne ""} { {*}$opts(-onerror) "Push not supported by server" }
            return
        }
        $self SendDisable $opts(-serviceJid) $opts(-node) \
            [mymethod OnOperationResult $opts(-command) $opts(-onerror)]
    }

    # Shared wire-building for enable, used by both the imperative `enable`
    # method and the declarative target-flush path below. $command is called
    # with the response stanza, same shape as `iq request -command`.
    # An fpush target's enable also carries the mute lists ($lists as
    # MuteLists answers them, worked out here when not given).
    method SendEnable {serviceJid node optList command {lists ""}} {
        set attrs [list -ns $NS -jid [jid norm $serviceJid]]
        if {$node ne $UNSET} { lappend attrs -node $node }
        set multi {}
        if {[IsFpush $optList]} {
            if {$lists eq ""} { set lists [$self MuteLists] }
            foreach var_ $MUTE_FIELDS key {muted mentions} {
                set vals [dict get $lists $key]
                if {[llength $vals]} { lappend multi $var_ $vals }
            }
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

    # ---- declarative multi-target registration (ROADMAP #13) --------------

    method TargetKey {serviceJid node} {
        return "$serviceJid\x1f$node"
    }

    method PersistTargets {} {
        [$client store] commit [list \
            [::tacky::storage::op_module_put_text \
                [$client account_id] $STORE_MODULE $STORE_KEY $Targets] \
            [::tacky::storage::op_module_put_text \
                [$client account_id] $STORE_MODULE $STORE_KEY_REMOVED $Removed]]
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
        array set opts [list -serviceJid "" -node $UNSET -options {}]
        array set opts $args
        if {$opts(-node) eq $UNSET || $opts(-node) eq ""} {
            error "push set_target: -node is required"
        }
        set err [$self ValidateJidNode $opts(-serviceJid) $opts(-node)]
        if {$err eq ""} {
            set err [$self ValidateOptions $opts(-options)]
        }
        if {$err ne ""} { error "push set_target: $err" }

        set key [$self TargetKey $opts(-serviceJid) $opts(-node)]
        dict set Targets $key [dict create \
            serviceJid $opts(-serviceJid) node $opts(-node) options $opts(-options)]
        dict unset Removed $key
        $self PersistTargets
        if {$Ready && $Support ne "unsupported"} {
            $self SendTarget $key [dict get $Targets $key]
        }
        return
    }

    method remove_target {args} {
        array set opts [list -serviceJid "" -node $UNSET]
        array set opts $args
        set err [$self ValidateJidNode $opts(-serviceJid) $opts(-node)]
        if {$err ne ""} { error "push remove_target: $err" }

        set key [$self TargetKey $opts(-serviceJid) $opts(-node)]
        if {![dict exists $Targets $key]} { return }
        dict unset Targets $key
        dict unset Sent $key
        dict unset Pending $key
        if {$Ready && $Support ne "unsupported"} {
            $self PersistTargets
            $self SendDisable $opts(-serviceJid) $opts(-node) \
                [mymethod OnOperationResult "" ""]
        } else {
            dict set Removed $key [dict create \
                serviceJid $opts(-serviceJid) node $opts(-node)]
            $self PersistTargets
        }
    }

    method targets {args} { return [dict values $Targets] }

    # Fired on every fresh <Ready>: every declared target goes out again, in
    # one batch, so no target is ever left correlated to a session that no
    # longer exists. Skipped entirely once the server has confirmed it has no
    # push support at all -- same local short-circuit as enable/set_target.
    method FlushAllTargets {} {
        if {$Support eq "unsupported"} { return }
        dict for {key target} $Removed {
            $self SendDisable [dict get $target serviceJid] [dict get $target node] \
                [mymethod OnRemovalFlushResult $key]
        }
        set lists ""
        dict for {key target} $Targets {
            if {$lists eq "" && [IsFpush [dict get $target options]]} {
                set lists [$self MuteLists]
            }
            $self SendTarget $key $target $lists
        }
    }

    # One declared target's enable, remembering which mute lists it went
    # with until the server answers (OnTargetFlushResult).
    method SendTarget {key target {lists ""}} {
        set optList [dict get $target options]
        if {[IsFpush $optList]} {
            if {$lists eq ""} { set lists [$self MuteLists] }
            dict set Pending $key $lists
        }
        $self SendEnable [dict get $target serviceJid] [dict get $target node] \
            $optList [mymethod OnTargetFlushResult $key $lists] $lists
    }

    # ---- fpush mute lists (see the module doc) ------------------------------

    # An fpush registration names its module or its envelope key; the mute
    # fields mean nothing to any other push service.
    proc IsFpush {optList} {
        expr {[dict exists $optList pushModule]
            || [dict exists $optList fpushEncryptionPublicKey]}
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
                dict set MutedAt $chat [clock milliseconds]
            } elseif {!$muted && $had} {
                dict unset MutedAt $chat
            }
            if {$muted != $had} { $self PersistMutedAt }
        }
        $self MuteChanged
    }

    method PersistMutedAt {} {
        [$client store] commit [list [::tacky::storage::op_module_put_text \
            [$client account_id] $STORE_MODULE $STORE_KEY_MUTED_AT $MutedAt]]
    }

    # Anything that may move the lists: one re-check after a quiet spell,
    # however many changes came in it.
    method MuteChanged {args} {
        if {$MuteTimer ne ""} { after cancel $MuteTimer }
        set ms [taco_setting_get $client push_mute_debounce_ms]
        if {![string is entier -strict $ms] || $ms < 0} { set ms $DefaultMuteDebounceMs }
        set MuteTimer [after $ms [mymethod MuteFire]]
    }

    # The lists moved: every declared fpush target is enabled again, in the
    # session it is registered in. Without a session (or push) nothing goes
    # out; the next <Ready> sends every target with the lists as they are.
    method MuteFire {} {
        set MuteTimer ""
        set lists [$self MuteLists]
        if {!$Ready || $Support eq "unsupported"} return
        set sent 0
        dict for {key target} $Targets {
            if {![IsFpush [dict get $target options]]} continue
            if {[dict getdef $Sent $key ""] eq $lists
                || [dict getdef $Pending $key ""] eq $lists} continue
            $self SendTarget $key $target $lists
            incr sent
        }
        if {!$sent} return
        # Counts only: the lists are JIDs, personal data.
        jlog debug "push: mute lists changed ([llength [dict get $lists muted]]\
            muted, [llength [dict get $lists mentions]] mentions-only),\
            $sent fpush targets enabled again"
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
        set now [clock seconds]
        set next ""
        set seen [dict create]
        set muted {}
        set mentions {}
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
                none {
                    lappend muted [list $at [expr {$future ? "$bare $until" : $bare}]]
                }
                mentions {
                    if {!$room} continue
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
        return [dict create muted [Latest $muted] mentions [Latest $mentions]]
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
        if {$UntilTimer ne ""} { after cancel $UntilTimer; set UntilTimer "" }
        if {$next eq ""} return
        set ms [expr {min(($next - $now) * 1000 + 1000, 86400000)}]
        set UntilTimer [after $ms [mymethod UntilFire]]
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
    method OnTargetFlushResult {key lists stanza} {
        if {[dict exists $Pending $key] && [dict get $Pending $key] eq $lists} {
            dict unset Pending $key
        }
        if {[xsearch $stanza -get @type] ne "result"} {
            dict unset Sent $key
            jlog warn "push: target flush rejected" -key $key \
                -reason [$self ErrorText $stanza "unknown error"]
            return
        }
        set Support supported
        if {$lists ne "" && [dict exists $Targets $key]} { dict set Sent $key $lists }
    }

    # Any answer settles a pending disable: a result, or an error (the
    # server has no such registration, or refuses the request), which a
    # retry on every later session would only repeat. No answer -- iq.tcl's
    # own remote-server-timeout when the stream went first -- leaves it for
    # the next <Ready>.
    method OnRemovalFlushResult {key stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {[dict get [stanza_error $stanza] condition] eq "remote-server-timeout"} return
            jlog warn "push: disable of a removed target rejected" -key $key \
                -reason [$self ErrorText $stanza "unknown error"]
        }
        if {![dict exists $Removed $key]} return
        dict unset Removed $key
        $self PersistTargets
    }

    method OnOperationResult {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror ne ""} {
                {*}$onerror [$self ErrorText $stanza "Push request failed"]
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

    method ErrorText {stanza fallback} {
        set text [dict get [stanza_error $stanza] text]
        if {$text eq ""} { return $fallback }
        return $text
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
            if {$var_ in $MUTE_FIELDS} {
                return "-options must not set $var_ (the push module fills it)"
            }
            if {$var_ in $seen} {
                return "-options repeats variable $var_"
            }
            lappend seen $var_
        }
        return ""
    }
}
