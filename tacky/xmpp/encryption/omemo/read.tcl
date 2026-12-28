if 0 {
    tacky_omemo_read - from an <encrypted/> to what is shown: the OMEMO
    module's part `read`.

    DoDecrypt has one element read (unwrap.tcl), heals what is broken, and
    says what came of it: plaintext, nothing to show, or a placeholder with
    its reason (Outcome). A live message, an archived one
    (decryptForwarded), a room's (decryptRoomMessage, RoomDecrypt) and what
    is no message at all (decryptElement, openKeyTransport, decrypt_content,
    decrypt_item) each come to it by their own road; the stanza the rest of
    the library then reads is made by SynthesisePlain.

    The checks it keeps: an envelope is for whom it was sent to and from
    whom it came, and of its time (OpenEnvelope, ExpectedTo); nothing beside
    the ciphertext is kept but what outside.tcl's tables allow, and what
    stands inside the envelope wins; a sender's JID is prepared before any
    row is asked for; what could not be read is never shown as the clear, and
    the name of another encryption, a sender's words, is cut and cleaned
    before it is shown (CleanName).
}

tacky::type tacky_omemo_read {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
    }

    # How far an OMEMO 2 envelope's <time/> may be after the stanza's time,
    # and before a stamp we vouch for (OpenEnvelope; XEP-0420), in seconds.
    typevariable SCE_AHEAD 86400
    typevariable SCE_BEHIND 2592000

    # The chat a 1:1 message from $peerJid is filed in, for its notice: a
    # room's private message under room/nick (message.tcl PeerChat), else
    # the peer's bare JID.
    method NoticeChatOf {stanza peerJid} {
        if {[$omemo PmRoom $stanza] eq ""} { return $peerJid }
        set from [xsearch $stanza -get @from]
        return "[jid norm [jid bare $from]]/[jid resource $from]"
    }

    # A peer's key transport opened with a message's rules (DoDecrypt).
    # Returns {status ok key K iv V device D trust T fingerprint F}, or
    # {status S reason R device D ...}: not_for_us, untrusted, duplicate,
    # no_session, crypto (not healed for a key transport), not_ready, refused.
    method openKeyTransport {encNode peerJid} {
        # As a message's sender is spelled (omemo.tcl SenderOf): the rows
        # are kept under the prepared JID.
        set peer [jid norm [jid bare $peerJid]]
        if {![$omemo IdentityLoaded]} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        set dev [dict get $r dev]
        set fp [dict get $r fp]
        set key [dict get $r body]
        if {[dict get $r kind] eq "plaintext"} {
            return [dict create status refused \
                reason "a message with a body, not a key transport" device $dev fingerprint $fp]
        }
        if {[dict get $r kind] ne "keytransport" || $key eq ""} {
            # A payload-less element that does not open is a key transport
            # without a key; why is Unwrap's word.
            set reason [dict get $r status]
            if {$reason eq ""} { set reason [dict get $r kind] }
            return [dict create status $reason reason $reason device $dev fingerprint $fp]
        }
        return [dict create status ok key $key iv [dict get [encFromNode $encNode] iv] \
            device $dev fingerprint $fp trust [$omemo trustOf $peer $dev]]
    }

    # An <encrypted/> not in a <message/> (a call's DTLS fingerprint) opened
    # with a message's rules: the same sessions, trust and heal. The result
    # names the sealing device and its trust, which a "verified" badge is made
    # of; one that did not open carries the ratchet's `cause` (DoDecrypt's
    # status: crypto and no_session are a broken session, which is healing).
    # `plaintext` is the payload's text, under OMEMO 2 its envelope's <body/>;
    # `content` is what else the envelope's <content/> held and `has_body`
    # whether it had a <body/> ({} and 1 under 0.3, whose payload is text).
    method decryptElement {encNode peerJid} {
        # As a message's sender is spelled (omemo.tcl SenderOf): the rows
        # are kept under the prepared JID.
        set peer [jid norm [jid bare $peerJid]]
        if {![$omemo IdentityLoaded]} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        set kind [dict get $r kind]
        set body [dict get $r body]
        set dev [dict get $r dev]
        if {$kind ne "plaintext"} {
            set reason [if {$body ne ""} {string cat $body} else {string cat $kind}]
            return [dict create status $kind reason $reason device $dev fingerprint [dict get $r fp] \
                cause [dict getdef $r status ""]]
        }
        return [dict create status ok plaintext $body device $dev fingerprint [dict get $r fp] \
            trust [$omemo trustOf $peer $dev] content [dict get $r content] \
            has_body [expr {[dict exists $r envelope] ? [dict get $r envelope has_body] : 1}]]
    }

    # The inverse, on an OMEMO 2 element from $peerJid outside a message,
    # opened with a message's rules (DoDecrypt: the same sessions, trust and
    # heal) and its envelope's affixes checked (<from/> the peer, <to/> us).
    # Returns {status ok content L body B device D fingerprint F trust T
    # envelope E}, the envelope's <content/> children but its <body/> in L,
    # that body's text in B, and E {time T to J has_body 0|1} (OpenEnvelope:
    # T and J "" when the envelope had no <time/> or <to/>), or {status S
    # reason R device D ...}: not_ready, refused (not an OMEMO 2 element, or
    # refused unread), or the decrypt_error's word.
    method decrypt_content {encNode peerJid} {
        # As a message's sender is spelled (omemo.tcl SenderOf): the rows
        # are kept under the prepared JID.
        set peer [jid norm [jid bare $peerJid]]
        if {[profileOf $encNode] ne "v2"} {
            return [dict create status refused reason "not an OMEMO 2 element" device ""]
        }
        if {![$omemo IdentityLoaded]} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        set dev [dict get $r dev]
        if {[dict get $r kind] ne "plaintext"} {
            set reason [dict get $r reason]
            if {$reason eq ""} { set reason [dict get $r kind] }
            return [dict create status [dict get $r kind] reason $reason device $dev \
                fingerprint [dict get $r fp]]
        }
        return [dict create status ok content [dict get $r content] body [dict get $r body] \
            device $dev fingerprint [dict get $r fp] trust [$omemo trustOf $peer $dev] \
            envelope [dict getdef $r envelope {time "" to "" has_body 0}]]
    }

    # The payload node of a PTE item $fromJid published (a contact's PEP, or
    # ours), opened with a message's rules (DoDecrypt) and its envelope's
    # affixes checked (<from/> $fromJid; <to/> us, or for an item of ours
    # whomever it names); `by` must name $fromJid. The ratchet consumes the
    # key, so an item opens once per device and a second open is {TACKY_PTE
    # duplicate}: a reader keeps what it read (XEP-0477 §4). Errors:
    # {TACKY_PTE MALFORMED|TYPE|BY} for the wrapper, TACKY_OMEMO_NOT_READY
    # with no identity yet, {TACKY_PTE <reason>} when it does not open.
    method decrypt_item {pteNode fromJid} {
        set accountJid [$omemo AccountJid]
        set w [::xmpp::client::pte::unwrap $pteNode]
        if {[dict get $w type] ne $::xmpp::client::pte::OMEMO2} {
            return -code error -errorcode {TACKY_PTE TYPE} "not an OMEMO 2 PTE item"
        }
        set peer [jid norm [jid bare $fromJid]]
        if {[catch {jid norm [dict get $w by]} by] || $by ne $peer} {
            return -code error -errorcode {TACKY_PTE BY} "the item names another publisher"
        }
        set enc [dict get $w inner]
        if {[profileOf $enc] ne "v2"} {
            return -code error -errorcode {TACKY_PTE MALFORMED} "no OMEMO 2 <encrypted/> inside"
        }
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        set r [$self DoDecrypt $enc $peer 0 0 [expr {$peer eq [jid norm $accountJid] ? "*" : ""}]]
        if {$r eq ""} {
            return -code error -errorcode {TACKY_PTE refused} "<encrypted/> refused"
        }
        set content [dict get $r content]
        if {[dict get $r kind] ne "plaintext"} {
            set why [dict get $r reason]
            if {$why eq ""} { set why [dict get $r kind] }
            return -code error -errorcode [list TACKY_PTE $why] "the item does not open here: $why"
        }
        if {[dict get $r body] ne "" || [llength $content] != 1} {
            return -code error -errorcode {TACKY_PTE MALFORMED} "the envelope holds no single payload"
        }
        return [lindex $content 0]
    }

    # The name of an encryption a peer's <encryption/> hint gives (its
    # `name`, or its namespace when it names none), as the notice may show
    # it: C0 and C1 controls made spaces, the invisible format characters
    # (bidi embeddings, overrides and isolates, zero-width ones; nick.tcl
    # CleanCarried's set) taken out, so the name cannot reorder or hide the
    # notice's own words, trimmed and cut at EME_NAME_MAX characters.
    proc CleanName {name} {
        set name [regsub -all {[\x00-\x1f\x7f-\x9f]+} $name " "]
        set name [regsub -all {[\u00ad\u0600-\u0605\u061c\u06dd\u070f\u08e2\u180e\u200b-\u200f\u202a-\u202e\u2060-\u2064\u2066-\u206f\ufeff\ufff9-\ufffb\U000110bd\U000110cd\U0001bca0-\U0001bca3\U0001d173-\U0001d17a\U000e0001\U000e0020-\U000e007f]+} $name ""]
        set name [string trim $name]
        set max $::xmpp::client::omemo::EME_NAME_MAX
        if {[string length $name] > $max} {
            set name "[string trimright [string range $name 0 [expr {$max - 2}]]]\u2026"
        }
        return $name
    }

    # The message the chat gets for one it cannot read: its routing and
    # server-side children, and a notice naming the method in place of the
    # sender's fallback body. `unreadable` on the node (never serialised) is
    # the row's `encryption`, `unreadable:<namespace>`. A Megolm event stays
    # in it: one read before the account's Matrix gateway is known waits for
    # its key after all once it is (chatrooms.tcl WaitAfterAll). So does an
    # <openpgp/>, which opens once the account's key is here (openpgp.tcl OpenOld),
    # and a mail gateway's <mail/> beside the notice of OpenPGP, for the
    # module that reads it once it is on (deltachat.tcl OpenOldRow).
    method SynthesiseUnreadable {origStanza ns name} {
        set name [CleanName $name]
        if {$name eq ""} { set name [CleanName $ns] }
        set children [list [dict create tag body tail {} children {} ns {} attrs {} \
            body "\[$name\] This message is encrypted in a way this client cannot read."]]
        foreach c [dict get $origStanza children] {
            if {[inTable $::xmpp::client::omemo::SERVER_SIDE $c]
                    || [inTable $::xmpp::client::omemo::PEER_SIGNALS $c]
                    || [inTable $::xmpp::client::omemo::EITHER_SIDE $c]
                    || ([dict get $c tag] eq "event" && $ns eq "https://ns.another.im/megolm/0"
                        && [dict getdef $c ns ""] eq $ns)
                    || ([dict get $c tag] eq "openpgp" && [dict getdef $c ns ""] eq "urn:xmpp:openpgp:0")
                    || ([dict get $c tag] eq "mail" && $ns eq "urn:xmpp:openpgp:0"
                        && [dict getdef $c ns ""] eq "https://ns.another.im/mail/0")} {
                lappend children $c
            }
        }
        if {$ns eq "urn:xmpp:openpgp:0" && [info commands ::tacky::xmpp::client::ox::Filed] ne ""} {
            ::tacky::xmpp::client::ox::Filed $client $origStanza
        }
        return [dict create tag message body {} tail {} children $children \
            ns [dict get $origStanza ns] attrs [dict get $origStanza attrs] \
            unreadable unreadable:$ns]
    }

    # A decrypt_error ($r) for a stanza with no <body/> beside its
    # ciphertext is no message this device missed: what is sealed with no
    # body is a peer signal (a receipt, a marker, a reaction, a retraction:
    # message.tcl SendSignal, changes.tcl WriteRetraction) or another message-less
    # element, and every message, ours and every OMEMO client's, carries
    # XEP-0384's fallback body. Such a failure is `dropped`: no placeholder
    # row, no day's run, no <DecryptFailed>, whether it came live, as a
    # carbon (ours or a peer's) or from the archive: a reinstalled device
    # would otherwise store our other devices' sealed receipts, not yet
    # keyed for it, as our own "[OMEMO] Message not encrypted for this
    # device". `untrusted` stays: it tells a changed identity key once
    # (Outcome), whatever carried it; and so does one that is not refused but
    # waits for its sender's list (Unwrap). The session repair a failure asks for
    # was queued by DoDecrypt already.
    method Unshown {stanza r {jid ""}} {
        if {[dict get $r kind] ne "decrypt_error" || [dict get $r reason] eq "untrusted"
                || [dict exists $r waits]} { return $r }
        # Nor is an element with no <payload/> (a key transport, a heartbeat),
        # a body beside it or not: opened, it is no message either.
        if {[llength [xsearch $stanza body]] && ([dict get $r reason] ni {not_for_us crypto}
                || [llength [xsearch $stanza encrypted payload]])} { return $r }
        jlog debug "OMEMO $jid/[dict get $r dev]: [dict get $r reason] on a stanza with no body\
            or no payload (a sealed signal, a key transport); no placeholder"
        return [dict replace $r kind dropped body ""]
    }

    # <DecryptFailed> for a decrypt_error, under $jid, with the room for a
    # room's message.
    method TellFailed {r jid {room ""}} {
        $client emit omemo <DecryptFailed> -jid $jid -device [dict get $r dev] \
            -reason [dict get $r reason] -text [dict get $r body] \
            {*}[expr {$room ne "" ? [list -room $room] : {}}]
    }

    # The plaintext message (SynthesisePlain) a decrypt result stands for:
    # bodyless for one with nothing to show.
    method PlainOf {stanza r} {
        set r [$self Unshown $stanza $r]
        set kind [dict get $r kind]
        # From a device its sender does not list: what stands beside the
        # ciphertext counts as little as what was in it (strays.tcl), and
        # the row says so by its sender_fp (message.tcl SenderUntrusted).
        if {$kind in {plaintext dropped} && [dict getdef $r unlisted 0]} {
            set node [if {$kind eq "dropped" || [unlistedActs [dict get $stanza children]]} {
                $self SynthesiseBodyless $stanza [dict get $r p]
            } else {
                $self SynthesisePlain $stanza [dict get $r body] claimed:[dict get $r fp] [dict get $r p] \
                    [dict get $r content]
            }]
            dict set node children [unlistedChildren [dict get $node children]]
            return [dict replace $node omemo_no_timer [list [dict get $r fp] 1]]
        }
        # A room's message that opened: the room was encrypted here
        # (WasEncrypted).
        if {$kind eq "plaintext" && [xsearch $stanza -get @type] eq "groupchat"} {
            catch {
                set from [jid norm [jid bare [xsearch $stanza -get @from]]]
                # Not in a room OMEMO is not on in: anybody may write there.
                # Nor in one that has not said what it is (RoomUnheard).
                if {([$omemo IsChannel $from] && ![$omemo RoomUnheard $from])
                        || ![llength [$omemo RoomReasons $from]]} { $omemo NoteEncrypted $from }
            }
        }
        if {$kind in {keytransport duplicate dropped own}} {
            return [$self SynthesiseBodyless $stanza [dict get $r p]]
        }
        set fp [dict get $r fp]
        if {$fp ne "" && [dict exists $r marked]} { set fp claimed:$fp[expr {[dict get $r marked] == 2 ? "+" : ""}] }
        set out [$self SynthesisePlain $stanza [dict get $r body] $fp [dict get $r p] \
            [dict get $r content] [if {$kind in {decrypt_error sealed}} {dict get $r reason}] \
            [expr {$kind eq "sealed"}]]
        # The timer of one whose device no list has named yet is the line's own
        # until one does (ephemeral.tcl Later).
        if {[dict exists $r early]} { dict set out omemo_no_timer [list [dict get $r fp] 0] }
        # Whose device sealed a room's message (RoomDecrypt), on the node
        # dict alone as omemo_profile is (message.tcl SealedBy).
        if {[dict exists $out omemo_profile] && [dict getdef $r sender ""] ne ""} {
            dict set out omemo_from [dict get $r sender]
        }
        # A :2 envelope with no <body/> that names a XEP-0466 timer is that
        # timer's negotiation sealed (ephemeral.tcl), read bodiless as one in
        # the clear is: an empty text would make a message of it.
        if {$kind eq "plaintext" && [dict get $r p] eq "v2"
                && ![dict get [dict getdef $r envelope {has_body 1}] has_body]
                && [llength [lmap c [dict get $r content] {
                    if {![inTable $::xmpp::client::omemo::EITHER_SIDE $c]} continue
                    set c
                }]]} {
            dict set out children [lmap c [dict get $out children] {
                if {[dict get $c tag] eq "body"} continue
                set c
            }]
        }
        return $out
    }

    # One <encrypted/> from $peerJid through Unwrap, with every side effect:
    # trust events, the heartbeat or answer, a republish, a heal (each held
    # until mam:<QueryEnd> during an archive query, $isMam 1; $isMam 2, a new
    # account's first walk, heals nothing; $isMam 3, the catch-up's peek, the
    # newest page read out of order, unwraps only what costs the ratchet
    # nothing the walk needs (PeekRefuses) and takes no refusal as a verdict:
    # the `sealed` result, for a row the walk opens in its turn). The result
    # is Outcome's, "" for an element refused unread (malformed). $when is when it was sent as we
    # can vouch for it (SentAt), 0 for now: the device's last activity.
    # $sceTo and $sceGroup are OpenEnvelope's. $noticeChat is the chat a
    # message is filed in, where a 0.3 session's first message is told
    # (LegacyStarted); "" for what is no message (a key transport, a call's
    # seal, a JET key, a PTE item). $relayed: the room named $peerJid as the
    # sender (Unwrap, invariant 6). $may is Unwrap's: what a message may be
    # read as from a device its sender does not list; "" for what is none.
    method DoDecrypt {encNode peerJid isMam {when 0} {sceTo ""} {sceGroup 0} {noticeChat ""} {relayed 0} {may ""}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set p [profileOf $encNode]
        if {[dict exists $encNode refused]} {
            jlog warn "OMEMO $p from $peerJid: [dict get $encNode refused], refused"
            return {}
        }
        # A key transport has no <payload>. An empty one is a message whose
        # text is "" (its ciphertext is as long as its plaintext).
        set hasPayload [expr {[llength [xsearch $encNode payload]] > 0}]
        # We publish no keys under a profile we do not speak: nothing under
        # it is for this device, and nothing is healed or answered.
        if {$p ni $::xmpp::client::omemo::PROFILES} {
            set dev [xsearch $encNode header -get @sid]
            jlog debug "OMEMO $p from $peerJid/$dev: not read, OMEMO $p is not spoken"
            set r [expr {$hasPayload ? [Failed not_for_us "" $p $dev] : [Result keytransport "" "" $p $dev]}]
            return [dict replace $r status not_for_us]
        }
        if {[catch {$omemo Unwrap $peerJid [encFromNode $encNode $Device] $when $relayed \
                [expr {$isMam == 3}] [expr {!$isMam}] [if {$sceGroup} {string cat $sceTo}] $may} d opts]} {
            if {[dict get $opts -errorcode] eq {TACKY_OMEMO STORAGE}} {
                jlog error "OMEMO $p from $peerJid: not read, the store failed: $d"
            } else {
                jlog warn "OMEMO $p from $peerJid: <encrypted/> refused: $d"
            }
            return {}
        }
        set dev [dict get $d sender_device]
        set status [dict get $d status]
        if {[dict get $d key_changed]} {
            $omemo OnIdentityChanged $peerJid $dev
        } elseif {[dict get $d trust_changed]} {
            $omemo EmitTrustList $peerJid
        }
        if {$isMam} { $omemo archived }
        jlog debug "OMEMO $p from $peerJid/$dev: $status[expr {$isMam ? " (mam)" : ""}][expr {
            $status eq "sealed" ? ", [dict get $d refused]: for the walk" : ""}]"
        if {$p eq "legacy" && $status in {ok payload} && ![dict get $d unlisted]} {
            set slot [list $peerJid $dev]
            if {[dict get $d session_new] && $peerJid ne $accountJid} {
                $omemo LegacyIsNew {*}$slot 1
            }
            if {$noticeChat ne "" && $status eq "ok" && $hasPayload
                    && ![dict get $d is_key_transport] && [$omemo LegacyIsNew {*}$slot]} {
                $omemo LegacyStarted $peerJid $dev $noticeChat
            }
        }
        # One empty message answers both XEP-0384's heartbeat (53 read with
        # none sent back) and a key exchange, which the sender repeats until
        # it reads something of ours; due whatever becomes of this message,
        # since the ratchet has moved.
        if {[dict get $d heartbeat_due] || [dict get $d ack_due]} {
            # The answer to a key exchange is stored for the sender's archive
            # (Heartbeat); a heartbeat alone is not.
            set stored [expr {[dict get $d ack_due] ? 2 : 1}]
            if {$isMam} {
                $omemo Postpone PostponedBeats [list $peerJid $dev $p] $stored
            } else {
                $client afterStanza [list $omemo Heartbeat $peerJid $dev $p [expr {$stored == 2}]]
            }
        }
        # A payload that failed its tag opened its key all the same: what the
        # ratchet did counts, and the session is as good as it was.
        if {$status in {ok payload}} {
            if {[dict get $d bundle_changed]} {
                if {$isMam} { $omemo republishLater } else { $omemo SchedulePublishBundle }
            }
            if {[dict get $d session_established]} { $omemo ResolvedBundleFetch $peerJid }
        }
        # Asked for again: a device that has only just listed itself is read
        # from its next message on (it repeats the key exchange until it is
        # answered).
        # A room names whom it likes: for a room message, what it names is
        # asked for only for a member of a room of ours, whose lists we read
        # anyway (a room no member list is read for is no OMEMO room); a
        # room's private message is written to us, one at a time, and its
        # sender's lists are asked for as a 1:1 sender's are.
        set mayFetch [expr {!$relayed || !$sceGroup || $peerJid eq $accountJid
            || [$omemo RoomPeer $peerJid]}]
        # A held message read again (ReplayUnlisted) was read against the
        # list just fetched: not asked for once more.
        if {$status eq "unlisted" && $mayFetch && ![$omemo ReplayingHeld]} { $omemo InboundListFetch $peerJid $p }
        # A room's message from a device we hold no row for: its key comes
        # from its bundle, asked for when its owner's own list names it, and
        # the device's next key exchange is read under it (it repeats one
        # until it is answered).
        if {$status eq "no_key" && $mayFetch} {
            if {[$omemo ListKnown $peerJid $p]} {
                $omemo FetchBundle $peerJid $dev $p
            } else {
                $omemo InboundListFetch $peerJid $p
            }
        }
        # A broken session heals, but not for a key transport: the heal's
        # answer is another, which our other devices cannot read either, and
        # the heal would ping-pong across the device list. A fault of the
        # ratchet's own (Unwrap logged it) is no broken session either.
        if {$status in {no_session crypto} && $hasPayload} {
            if {[dict get $d refused] eq "internal"} {
                jlog debug "OMEMO $p from $peerJid/$dev: the ratchet's fault, no heal"
            } elseif {$relayed && [$omemo Session $peerJid $dev $p] eq ""} {
                # A room may name anyone as the sender: no key exchange goes
                # out to a device on its word alone (invariant 6).
                jlog debug "OMEMO $p from $peerJid/$dev: named by a room, no session, no heal"
            } elseif {$isMam == 2} {
                jlog debug "OMEMO $p from $peerJid/$dev: first walk, no heal"
            } elseif {$isMam} {
                $omemo Postpone PostponedHeals [list $peerJid $dev $p]
            } else {
                $omemo Heal $peerJid $dev $p
            }
        }
        set r [$self Outcome $d $p $hasPayload $peerJid $sceTo $sceGroup $when]
        if {$r eq ""} { return {} }
        if {[dict get $d unlisted]} { set r [$omemo UnlistedWords $r] }
        # (Asked for by their being there: PlainOf, Unshown, KeyWait.)
        foreach k {early marked waits} { if {[dict get $d $k]} { dict set r $k [dict get $d $k] } }
        if {$status eq "unlisted" && $may ne ""} { dict set r pool unlisted }
        return [dict replace $r status $status]
    }

    # What Unwrap's answer $d means (DoDecrypt), with no side effect but the
    # envelope's log line.
    method Outcome {d p hasPayload peerJid sceTo sceGroup {when 0}} {
        set dev [dict get $d sender_device]
        set fp [dict get $d sender_fingerprint]
        set status [dict get $d status]
        # A payload-less element that does not open has nothing to show: a
        # key transport for our other devices carries no key for us by
        # design.
        if {!$hasPayload && $status in {not_for_us unlisted no_key no_session crypto unattributed}} {
            return [Result keytransport "" $fp $p $dev]
        }
        switch -- $status {
            ok {
                if {[dict get $d is_key_transport]} {
                    return [Result keytransport [dict get $d key] $fp $p $dev]
                }
                if {[prof $p envelope]} { return [$self OpenEnvelope $d $peerJid $sceTo $sceGroup $when] }
                # 0.3's privacy padding is trailing whitespace.
                if {[catch {encoding convertfrom -profile strict utf-8 [dict get $d plaintext]} body]} {
                    return [Failed malformed $fp $p $dev]
                }
                return [Result plaintext [string trimright $body " \t"] $fp $p $dev]
            }
            duplicate { return [Result duplicate "" $fp $p $dev] }
            sealed { return [Result sealed "" $fp $p $dev [dict get $d refused]] }
            untrusted {
                # Told once, when the change is detected; the same new key
                # again has nothing new to say.
                if {[dict get $d trust_changed] && $hasPayload} {
                    return [Failed untrusted $fp $p $dev]
                }
                return [Result dropped "" $fp $p $dev]
            }
            no_session { return [Failed crypto $fp $p $dev] }
            unattributed - elsewhere { return [Failed sce $fp $p $dev] }
            not_for_us - unlisted - no_key - payload - crypto { return [Failed $status $fp $p $dev] }
        }
        return {}
    }

    # A :2 message Unwrap opened ($d): its XEP-0420 envelope unwrapped with
    # its affixes checked (<from/> $peerJid; <to/> $sceTo, our bare JID when
    # "", whatever it names when "*", and present for a room's message, $group
    # 1) into a plaintext result, the <body/> its text and the rest of
    # <content/> its `content`. Affixes that do not check are the `sce`
    # placeholder, no envelope at all the `malformed` one.
    #
    # The <time/> affix is checked against the stanza's time, as XEP-0420
    # has a receiver do: $when, the stamp DoDecrypt was given
    # (SentAt: one we can vouch for, 0 for none, when now stands in). A
    # <time/> more than SCE_AHEAD after it is refused -- no sender encrypts
    # after it sends, so that is a clock gone wrong or a stamp made up -- and,
    # against a vouched stamp, one more than SCE_BEHIND before it: an
    # archive's or offline store's stamp is when the server took the stanza,
    # and a message encrypted that long before it was sent is a replay. With
    # no stamp to vouch for, the past is not bounded: a message may wait in
    # offline storage for as long as its reader stays away.
    method OpenEnvelope {d peerJid sceTo {group 0} {when 0}} {
        set accountJid [$omemo AccountJid]
        set dev [dict get $d sender_device]
        set fp [dict get $d sender_fingerprint]
        if {$sceTo eq ""} { set sceTo $accountJid }
        if {$sceTo eq "*"} {
            # An item of our own (decrypt_item): addressed to whomever it was
            # for.
            set sceTo $accountJid
            catch {
                set to [xsearch [::tacky::xmpp::sce::parse [dict get $d plaintext]] to -get @jid]
                if {$to ne ""} { set sceTo $to }
            }
        }
        if {[string is wide -strict $when] && $when > 0} {
            set timeCheck [list -stamp $when -skew $SCE_AHEAD -behind $SCE_BEHIND]
        } else {
            set timeCheck [list -stamp [tacky::clock seconds] -skew $SCE_AHEAD -behind -1]
        }
        if {[catch {::tacky::xmpp::sce::unwrap [dict get $d plaintext] \
                -from $peerJid -to $sceTo -groupchat $group {*}$timeCheck} env opts]} {
            set ec [dict getdef $opts -errorcode ""]
            jlog warn "OMEMO v2 from $peerJid/$dev: envelope refused ($ec): $env"
            if {[lindex $ec 0] eq "TACKY_SCE" && [lindex $ec 1] in {
                    NO_FROM FROM_MISMATCH NO_TO TO_MISMATCH BAD_TIME TIME_SKEW}} {
                return [Failed sce $fp v2 $dev]
            }
            return [Failed malformed $fp v2 $dev]
        }
        set body ""
        set hasBody 0
        set content {}
        foreach c [dict get $env content] {
            if {[dict get $c tag] eq "body"
                    && [dict get $c ns] in [list $::xmpp::client::omemo::NS_CLIENT ""]} {
                set body [dict get $c body]
                set hasBody 1
                continue
            }
            lappend content $c
        }
        # What decrypt_content's callers check beyond the affixes: the
        # envelope's <time/> (epoch seconds, "" for none; time_us the same in
        # microseconds, time_exact 1 when it had a fraction), its <to/> (""
        # for none, which unwrap allows a 1:1 message) and whether <content/>
        # held a <body/> at all, empty or not.
        return [dict merge [Result plaintext $body $fp v2 $dev "" $content] \
            [dict create envelope [dict create time [dict get $env time] \
                time_us [dict getdef $env time_us ""] time_exact [dict getdef $env time_exact 0] \
                to [dict get $env to] has_body $hasBody]]]
    }

    # The bare JID a 1:1 message's envelope must be addressed to: ours, or,
    # for our own message from another device (a sent carbon, the archive),
    # the one it went to.
    method ExpectedTo {stanza peerJid} {
        set accountJid [$omemo AccountJid]
        if {$peerJid ne $accountJid} { return $accountJid }
        set to [xsearch $stanza -get @to]
        if {$to eq "" || [catch {jid bare $to} bare]} { return $accountJid }
        return $bare
    }

    # The plaintext <message/> in place of an encrypted one: its attributes,
    # and the outer children allowed to stand in the clear (<stanza-id/> above
    # all, which messagestore dedups by). `decrypted`, `sender_fp` and
    # `omemo_profile` are on the node dict alone, never serialised, so no peer
    # can forge them.
    #
    # The rule for the rest is XEP-0420's: a child is either the server's
    # (routing, archiving, ids and stamps) and in the clear, or content inside
    # the envelope, where the ratchet vouches for it. What tacky_message reads
    # here is the sender's word, so an outer child copied in would hand the
    # server what the encryption denies it: a <replace/> pointing the body at
    # another message, an <x oob/> hanging a file on it, a <fallback/> cutting
    # its text. The outer children are read against outsideOk and nothing
    # else; 0.3, which has no envelope, has LEGACY_OUTSIDE.
    #
    # $content, the rest of a :2 envelope's <content/>, is kept beside the
    # body, but for what is the server's to say (SERVER_SIDE, which inside an
    # envelope is the sender's claim about the server) and the encryption's
    # own elements.
    #
    # $failed is a placeholder's DECRYPT_FAILED word. not_for_us, crypto
    # (which heals itself) and unknown_sender mark the node
    # `omemo_unreadable`: message.tcl counts such a message in its chat's run
    # of the day rather than storing it, but for one that arrives live.
    # $sealed: the catch-up's peek left the message for the walk (DoDecrypt,
    # $failed why): an empty message marked `omemo_sealed`, which message.tcl
    # stores as a placeholder with the stanza as it came, to open in order.
    # $fp is `claimed:` and the key for a message from a device its sender
    # does not list.
    # `untrusted` marks it `omemo_key_changed`: no such message but a
    # warning, a row of its own always (message.tcl Open).
    method SynthesisePlain {origStanza plaintext fp p {content {}} {failed ""} {sealed 0}} {
        set out [dict create tag message body {} tail {} children {} \
            ns [dict get $origStanza ns] attrs [dict get $origStanza attrs] \
            decrypted 1 sender_fp $fp]
        if {$sealed} { dict set out omemo_sealed $failed }
        # The profile that decrypted it, for the row's omemo_profiles: a
        # placeholder has no sender_fp, and so none.
        if {$fp ne "" && $p ne ""} { dict set out omemo_profile $p }
        if {$failed in {not_for_us crypto unknown_sender}} { dict set out omemo_unreadable $failed }
        if {$failed eq "untrusted"} { dict set out omemo_key_changed 1 }
        # An archive's node stays one (message.tcl NickIsOurs).
        if {[dict exists $origStanza archived]} {
            dict set out archived [dict get $origStanza archived]
        }
        # An empty plaintext is a message: an empty one (parse.tcl
        # HasBody). What has no message at all is SynthesiseBodyless.
        set bodyChild [dict create tag body body $plaintext tail {} children {} ns {} attrs {}]
        set emeNs [expr {$p eq "" ? [ns legacy] : [ns $p]}]
        set emeChild [dict create tag encryption body {} tail {} children {} \
            ns $::xmpp::client::omemo::NS_EME attrs [dict create namespace $emeNs name OMEMO]]
        set children [list $bodyChild $emeChild]
        set droppedIn {}
        set inside {}
        foreach c $content {
            if {[inTable $::xmpp::client::omemo::EITHER_SIDE $c]} {
                lappend inside [list [dict get $c ns] [dict get $c tag]]
            }
            if {[inTable $::xmpp::client::omemo::SERVER_SIDE $c]
                    || [dict get $c tag] in {body encrypted encryption envelope}} {
                lappend droppedIn [dict get $c tag]
                continue
            }
            lappend children $c
        }
        if {[llength $droppedIn]} {
            jlog debug "OMEMO $p: <[join $droppedIn {/> <}]/> inside the envelope ignored"
        }
        set droppedOut {}
        # A share is read once, and only of a file the sealed body names.
        set shareable [is_aesgcm_url [string trim $plaintext]]
        foreach c [dict get $origStanza children] {
            if {[dict get $c tag] in {encrypted body encryption}} continue
            # The envelope's own <ephemeral/> wins over one beside it.
            if {[list [dict get $c ns] [dict get $c tag]] in $inside} {
                lappend droppedOut [dict get $c tag]
                continue
            }
            if {[outsideOk $c $p [expr {$fp ne "" && $failed eq "" && !$sealed}]]} {
                if {$p eq "legacy" && [dict get $c tag] in {file-sharing reference}} {
                    set c [if {$shareable} { legacyShare $c }]
                    if {$c eq ""} {
                        lappend droppedOut share
                        continue
                    }
                    set shareable 0
                }
                if {[dict get $c tag] eq "fallback"} { dict set c outside 1 }
                # A veil, not its hint: words anybody on the way can write.
                if {$p eq "legacy" && [dict get $c tag] eq "spoiler"} { dict set c body "" }
                lappend children $c
            } else {
                lappend droppedOut [dict get $c tag]
            }
        }
        if {[llength $droppedOut]} {
            jlog debug "OMEMO $p: unencrypted <[join $droppedOut {/> <}]/> beside the ciphertext ignored"
        }
        dict set out children $children
        return $out
    }

    # SynthesisePlain for a result with nothing to show (a key transport, a
    # duplicate, our own send coming back, one we drop): the same stanza
    # with no <body> at all, which parse.tcl's ClassifyMessage does not
    # store. (An empty <body/> would be an empty message.)
    method SynthesiseBodyless {origStanza p} {
        set out [$self SynthesisePlain $origStanza "" "" $p]
        dict set out children [lmap c [dict get $out children] {
            if {[dict get $c tag] eq "body"} continue
            set c
        }]
        return $out
    }

    # An archived message (MAM): returned unchanged when it is not OMEMO, else
    # the plaintext message made of it. Every result with nothing to show is a
    # plaintext message with no <body>, never the original, whose fallback
    # text would land in the chat as a phantom message. not_for_us and crypto
    # come back marked `omemo_unreadable`, for message.tcl to count in the
    # day's run. $mode 1 is a new account's first walk (accountwalk.tcl
    # FirstWalkLive): its archive predates this device's keys, so no session
    # repair is queued for it (DoDecrypt's isMam 2). $mode `peek` is the
    # catch-up's newest page, read before the walk brings what came before
    # it: what the ratchet may not open out of order comes back as an empty
    # message marked `omemo_sealed` (SynthesisePlain), for message.tcl to
    # keep sealed until the walk's copy opens it in its turn (isMam 3).
    # $mode wait and end: a message that waited for its sender's device
    # (KeyWait), read again, and for the last time.
    method decryptForwarded {msgNode {ts ""} {mode 0}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set when [expr {[string is wide -strict $ts] && $ts > 0 ? $ts / 1000000 : 0}]
        # One that waited (KeyWait) is read as a live message is, its key
        # exchange counted and its answers sent at once.
        set how [expr {$mode in {wait end} ? $mode : ""}]
        set mam [expr {$how ne "" ? 0 : $mode eq "peek" ? 3 : $mode ? 2 : 1}]
        # An archived bounce is still a bounce (OnMessage).
        if {[xsearch $msgNode -get @type] eq "error"} { return $msgNode }
        if {![::xmpp::client::omemo::hasSealParts $msgNode]} { return $msgNode }
        set encNode [$omemo FindEncrypted $msgNode]
        if {$encNode eq ""} {
            set foreign [$omemo ForeignEncryption $msgNode]
            if {$foreign eq ""} { return $msgNode }
            return [$self SynthesiseUnreadable $msgNode {*}$foreign]
        }
        set p [profileOf $encNode]
        # The sender is the occupant the room vouches for (RoomDecrypt), never
        # the room's own JID.
        if {[xsearch $msgNode -get @type] eq "groupchat"} {
            set room [roomOf [xsearch $msgNode -get @from]]
            # Opened live, as a 1:1 signal is known below.
            if {$room eq "" || [$omemo SignalSeen $msgNode "" $room]} {
                return [$self SynthesiseBodyless $msgNode $p]
            }
            set r [$self RoomDecrypt $room $msgNode $encNode $mam $when]
            if {$r eq ""} { return [$self SynthesiseBodyless $msgNode $p] }
            set r [$self Unshown $msgNode $r $room]
            set sender [dict get $r sender]
            if {[$omemo KeyWait $msgNode $r $sender $how]} { return [$omemo Waiting $msgNode $r $sender] }
            if {$how eq "" && $sender eq "" && [dict getdef $r reason ""] eq "unknown_sender"
                    && [set by [$omemo AskSender $room $msgNode $encNode 1]] ne ""} {
                return [$omemo Waiting $msgNode $r {*}$by]
            }
            if {$how ne "" && [dict get $r kind] eq "decrypt_error"} {
                $self TellFailed $r [if {$sender ne ""} {string cat $sender} else {xsearch $msgNode -get @from}] $room
            } else {
                $self TellRefused $r $sender $room
            }
            return [$omemo Opened [$self PlainOf $msgNode $r] $msgNode $r "" $room]
        }
        set sid [xsearch $encNode header -get @sid]
        if {![isWireId $sid] || $sid <= 0} {
            return [$self SynthesiseBodyless $msgNode $p]
        }
        if {![$omemo IdentityLoaded]} { return [$self PlainOf $msgNode [Failed not_for_us "" $p $sid]] }
        set from [xsearch $msgNode -get @from]
        set peerJid [$omemo SenderOf $from]
        # A room's private message: its occupant's by the occupant-id the room
        # vouches for, or nobody's (RoomSender).
        set room [$omemo PmRoom $msgNode]
        if {$room ne ""} {
            set peerJid [$omemo RoomSender $room $msgNode 1]
            if {$peerJid eq ""} { return [$self PlainOf $msgNode [Failed unknown_sender "" $p $sid]] }
        }
        # Our own message echoed by the archive: its row holds the text.
        if {$peerJid eq $accountJid && $sid == $Device} {
            return [$self SynthesiseBodyless $msgNode $p]
        }
        # A message with no body opened live (NoteSignal): no row holds it,
        # and its key is spent. Read again it would fail once the ratchet
        # left its chain, a run's "could not be decrypted" for a receipt
        # long applied.
        if {[$omemo SignalSeen $msgNode $peerJid]} {
            return [$self SynthesiseBodyless $msgNode $p]
        }
        set r [$self DoDecrypt $encNode $peerJid $mam $when [$self ExpectedTo $msgNode $peerJid] \
            0 [$self NoticeChatOf $msgNode $peerJid] [expr {$room ne ""}] [if {$room eq ""} {
                $omemo UnlistedMay $msgNode $peerJid $p [if {$how ne ""} {dict getdef $msgNode omemo_reads 0}] \
                    [switch -- $how { end {string cat 0} wait {string cat 1} default {string cat room} }]
            }]]
        if {$r eq ""} { return [$self SynthesiseBodyless $msgNode $p] }
        if {$room eq "" && [dict getdef $r status ""] eq "ok" && [$omemo SenderOf $from] eq $peerJid} {
            $omemo NoteResource $from $sid $when
        }
        set r [$self Unshown $msgNode $r $peerJid]
        if {[$omemo KeyWait $msgNode $r $peerJid $how]} { return [$omemo Waiting $msgNode $r $peerJid] }
        if {$how ne "" && [dict get $r kind] eq "decrypt_error"} {
            $self TellFailed $r $peerJid
        } else {
            $self TellRefused $r $peerJid
        }
        # XEP-0450: a trust message the archive kept (one sent while we were
        # away) is read as a live one is, once per stanza (AtmOnce).
        if {[dict get $r kind] eq "plaintext" && [dict get $r p] eq "v2"} {
            set tm [$omemo AtmFind [dict get $r content]]
            if {$tm ne ""} {
                if {[$omemo AtmOnce $msgNode $peerJid]} {
                    $omemo AtmReceived $peerJid [dict get $r dev] $tm [$omemo AtmWhenArchived $r $ts]
                }
                # One with no body is nothing for the chat, as live.
                if {![dict get [dict getdef $r envelope {has_body 0}] has_body]} {
                    return [$self SynthesiseBodyless $msgNode $p]
                }
            }
        }
        return [$omemo Opened [$self PlainOf $msgNode $r] $msgNode $r $peerJid]
    }

    # An archived message whose XEP-0420 envelope was
    # refused (`sce`: a <from/> or <to/> for another conversation, a <time/>
    # out of bounds of the archive's stamp) is told as <DecryptFailed> as a
    # live one is: a message forged or replayed while we
    # were away is a refusal the host hears of, beside its placeholder row.
    # The other failures of a catch-up stay the row alone (a day's run of
    # unreadable ones, message.tcl). Told once: the walk's or a re-walk's
    # copy of a message the ratchet already moved past is a duplicate.
    method TellRefused {r jid {room ""}} {
        if {[dict get $r kind] ne "decrypt_error" || [dict get $r reason] ne "sce"} return
        $self TellFailed $r $jid $room
    }

    # One room message's <encrypted/> through DoDecrypt as its sender: the
    # result with `sender` added, kind `own` for our own message reflected
    # (its row holds the text), "" for a malformed element. A sender the room
    # has not named is `unknown_sender`.
    method RoomDecrypt {room stanza encNode isMam {when 0}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set p [profileOf $encNode]
        set sid [xsearch $encNode header -get @sid]
        if {![isWireId $sid] || $sid <= 0} { return "" }
        # No identity yet: nothing is keyed for this device, and the room gets
        # the placeholder rather than lose the message as malformed.
        if {![$omemo IdentityLoaded]} { return [dict replace [Failed not_for_us "" $p $sid] sender ""] }
        set sender [$omemo RoomSender $room $stanza $isMam]
        if {$sender eq ""} {
            jlog debug "OMEMO $room: [xsearch $stanza -get @from] is no occupant whose\
                real JID the room gave; not decrypted"
            return [dict replace [Failed unknown_sender "" $p $sid] sender ""]
        }
        if {$sender eq $accountJid && $sid == $Device} {
            return [dict replace [Result own "" "" $p $sid] sender $sender]
        }
        set r [$self DoDecrypt $encNode $sender $isMam $when $room 1 $room?join 1]
        if {$r eq ""} { return "" }
        return [dict replace $r sender $sender]
    }

    # A live groupchat message, from tacky_muc: the stanza to take in (itself
    # when not OMEMO, else the plaintext message made of it), or "" when there
    # is nothing to show. A failure is told as <DecryptFailed> with the room,
    # and the chat gets its placeholder.
    method decryptRoomMessage {room stanza} {
        set encNode [$omemo FindEncrypted $stanza]
        if {$encNode eq ""} { return $stanza }
        set room [roomOf $room]
        set r [$self RoomDecrypt $room $stanza $encNode 0 [$omemo SentAt ${room}?join $stanza]]
        if {$r eq ""} {
            jlog warn "OMEMO: malformed <encrypted/> in $room; a placeholder in its place" -stanza $stanza
            set r [dict replace [Malformed $encNode] sender ""]
        }
        set r [$self Unshown $stanza $r $room]
        set kind [dict get $r kind]
        set sender [dict get $r sender]
        if {$kind in {keytransport duplicate dropped}} {
            jlog debug "OMEMO $kind from $room ($sender/[dict get $r dev])"
            return ""
        }
        if {[$omemo KeyWait $stanza $r $sender]} { return [$omemo Waiting $stanza $r $sender] }
        if {$sender eq "" && [dict getdef $r reason ""] eq "unknown_sender"
                && [set by [$omemo AskSender $room $stanza $encNode 0]] ne ""} {
            return [$omemo Waiting $stanza $r {*}$by]
        }
        if {$kind eq "decrypt_error"} {
            $self TellFailed $r [if {$sender ne ""} {string cat $sender} else {xsearch $stanza -get @from}] $room
        }
        return [$omemo Opened [$self PlainOf $stanza $r] $stanza $r "" $room]
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_read { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
