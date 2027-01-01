if 0 {
    tacky_message_sending - a line of ours, from the call to the wire: the
    message module's part `sending`.

    `send` makes the message as compose.tcl has it and the row it is kept as,
    a step a kind of content: what it answers, what it is a caption of, a
    place, a card or a poll, a sticker, buttons, a link's preview. Then the
    stanza is built, the row stored with how that went, and the stanza
    written. Files have their own way (files/), and a secret chat's or a
    carried chat's lines their module (writers.tcl).

    The face:
      send ARGS             the wire's `send`; -attach_ts, -attach_ref,
                            -location, -content, -sticker and
                            -sealed_only are the library's own
      send_location, send_contact ARGS   the wire's
      linkOf OID            the link whose preview the row waits for, or ""
      linkGone OID          its words name the link no more

    Asked of the module, what decides: writers, sealing mode, lobby written,
    RefuseRoomAddress. The rest: compose wire, replies, ResolveMentions,
    QuickRoute, RowArgs, DeriveAddressing, the line's order (FlushHeld,
    HeldBefore, Hold), the way out (MarkWired, WriteOrFail, RetrySend) and the
    chat's list (EmitMessagePatch, EmitTail, ReadBySend).
}

tacky::type tacky_message_sending {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    # own_id -> the link while a sent row waits on its XEP-0511 preview (linkmeta
    # WaitFor, SEND_WAIT_MS at most): compose row builds nothing of it until
    # LinkReady sends it. Memory-only: after a restart it goes
    # without waiting.
    variable Links {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # Durable: stored before it is written, confirmed by the echo or the ack.
    #
    # 1. Generate a unique ID, build the stanza (may need OMEMO).
    # 2. Persist to DB. server_status='pending' if we wrote to the wire
    #    or expect to retry; 'failed' if the build said TERMINAL.
    # 3. Emit <New> so the GUI can display immediately (optimistic).
    # 4. Write stanza to server if one exists.
    #
    # OMEMO cold-cache path: encrypt throws TACKY_OMEMO_NOT_READY,
    # message persists pending without going on the wire, warming runs
    # in the background, OnOmemoSessionReady drives a retry. Reuses
    # the existing pending-row machinery rather than a separate
    # outbox/queue.
    #
    # Confirmation (pending → "", server has it) happens via two paths:
    #   MUC:  server echoes the message back with our id; the echo hits
    #         `ingestLive`, where `reconcile` finds the pending row and
    #         flips it to ''.
    #   1:1:  SM ack confirms the server received the stanza; `OnSmAck`
    #         calls `confirmByOwnIds` on the messagestore.
    # Both paths emit <Status> so the GUI can show the checkmark.
    #
    # On reconnect, `RetryPending` resends any still-pending messages
    # with the same id, so the echo/ack cycle can complete.
    #
    # -thread $id ?-thread_parent $id? puts the message in a XEP-0201 thread
    # (chatthreads.tcl). A message in a thread replies to the thread's root --
    # the message whose id the thread id is, when it is stored here -- unless
    # the caller named a -reply_to_id of its own: a reader without threads
    # then sees it as a reply to the message it belongs under, and one with
    # XEP-0428 alone sees the quote.
    #
    # -mentions {{begin B end E uri xmpp:...} ...} marks mentions:
    # code-point offsets into -body, end exclusive, each naming who is
    # mentioned by an xmpp: URI (a contact's bare JID, a room occupant's
    # room@service/nick). They are checked before anything is stored (an
    # error names the first that is out of the body or not an xmpp: JID),
    # stored with the row, and sent with the offsets moved past a reply's
    # quote, which the wire body starts with: each as a XEP-0372
    # <reference type='mention'/> and, since 1.0.5, a XEP-0513 <mention/>
    # beside it naming the person by the caller's occupant_id or jid, else
    # by the occupant id of whoever is in the room under the uri's nick
    # (where the room vouches for ids), else by their real JID (where the
    # room shows it), else, for a uri that names no room occupant, by its
    # bare JID; a room occupant known by none of these gets the reference
    # alone (ResolveMentions). kind `everyone` and kind `role` (role
    # moderator, participant or visitor) mention the room or a role in it
    # as XEP-0513 groups (#channel, #moderators, ...), with no reference:
    # their begin and end are optional (none, or 0 and 0, marks no span)
    # and so is their uri, which the row keeps as xmpp:<room>; outside a
    # room they are an error. noping and active are read off what arrives,
    # never sent.
    #
    # In a room a person's mention goes in the body as the plain nick, the
    # way XEP-0513's example writes it, so a client without explicit
    # mentions still alerts on its nick in the text: an "@" a span starts
    # with is dropped from the body and the span covers the nick alone, and
    # one that opens the message gets the conventional ":" after it
    # ("@ann hi" goes as "ann: hi"; PlainNickMentions). Group mentions
    # ("@all") are sent as given.
    #
    # Answers the stored row's timestamp (the key its <New> carries), so a
    # host can match the bubble it drew while waiting.
    method send {args} {
        set args [$message RowArgs $args 0 -reply_to_id -reply_ts]
        array set opts {-mentions {} -silent 0 -link_preview 1 -thread "" -thread_parent "" -reply_ts ""
            -attach_ts "" -attach_ref "" -location "" -content "" -sticker "" -require_encryption 0 -sealed_only 0}
        array set opts $args
        CheckThreadParent opts
        # XEP-0439: the buttons the message offers, checked
        # before anything is stored (QuickFromArgs).
        set quick [QuickFromArgs send [if {[info exists opts(-responses)]} {string cat $opts(-responses)}] \
            [if {[info exists opts(-actions)]} {string cat $opts(-actions)}]]
        array unset opts -responses
        array unset opts -actions
        set quick [$message QuickRoute send $opts(-chat) $quick opts]
        # XEP-0511 (linkpreview.tcl): 0 sends no preview of a link in the body.
        set linkPreview [expr {![string is boolean -strict $opts(-link_preview)]
            || $opts(-link_preview)}]
        unset opts(-link_preview)
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent)}]
        # XEP-0382: the whole message a spoiler, with an optional hint
        # (SpoilerArgs). A secret chat or a Matrix one has no such thing
        # and sends the words as they are.
        lassign [SpoilerArgs opts] spoiler spoilerHint
        set given [array get opts]
        foreach k {-thread -thread_parent -reply_ts -attach_ts -attach_ref -location -content -sticker} {
            if {![dict exists $args $k]} { dict unset given $k }
        }
        # A secret chat's and a carrier's goes encrypted or not at all by itself.
        dict unset given -require_encryption
        dict unset given -sealed_only
        set private [$message writers private $opts(-chat)]
        if {$private ne ""} { return [$client $private Send {*}[ReplyTsOut $given]] }
        set opts(-mentions) [XmlTextMentions $opts(-body) $opts(-mentions)]
        set opts(-body) [XmlText $opts(-body)]
        dict set given -mentions $opts(-mentions)
        dict set given -body $opts(-body)
        # An encrypted Matrix chat (matrix.tcl): Megolm through its gateway.
        set writer [$message writers other $opts(-chat)]
        if {$writer ne ""} {
            if {[$message writers of $opts(-chat)] ne ""} { dict set given -require_encryption $opts(-require_encryption) }
            return [$client $writer Send {*}[ReplyTsOut $given]]
        }
        $message RefuseRoomAddress send $opts(-chat)
        set sealedOnly [string is true -strict $opts(-require_encryption)]
        if {$sealedOnly} { $message sealedonly need send $opts(-chat) }
        set checked [CheckMentions $opts(-body) $opts(-mentions)]
        if {[IsRoomChatJid $opts(-chat)]} {
            lassign [PlainNickMentions $opts(-body) $checked] opts(-body) checked
        }
        set mentions [$message ResolveMentions $opts(-chat) $checked]

        set ts [tacky::clock microseconds]
        set oid [dict getdef $opts(-content) id ""]
        if {$oid eq ""} { set oid [new_wire_id] }
        lassign [$message DeriveAddressing $opts(-chat)] msgType toJid fromJid fromRes
        set asked [$message sealing asksFirst $opts(-chat)]
        set encMode [$message sealing mode $opts(-chat) $msgType]
        # Encrypted or not at all (sealedonly.tcl), kept before the row is
        # there. -sealed_only: a caption of a file sent so, which follows by
        # itself: its caller is gone, so its row says that it did not go.
        set barred 0
        if {$sealedOnly || $opts(-sealed_only)} {
            set barred [expr {![Encrypts $encMode]}]
            if {$barred && $sealedOnly} { $message sealedonly refuse send $opts(-chat) }
            $message sealedonly mark $oid $opts(-chat)
        }
        # The message, and the row beside what is the message's own.
        set out [dict create chat $opts(-chat) to $toJid type $msgType id $oid enc $encMode \
            body $opts(-body) reply_id "" reply_to "" quote_end 0 extra {} outside {} \
            thread $opts(-thread) thread_parent $opts(-thread_parent)]
        if {$spoiler} { dict set out spoiler $spoilerHint }
        set row {}
        $self Reply $opts(-reply_ts) out
        if {$opts(-attach_ts) ne ""} { $self Caption $opts(-attach_ts) $opts(-attach_ref) $mentions out row }
        # Content, like the body: inside an OMEMO envelope with it.
        dict set out extra [MentionNodes $mentions [dict get $out quote_end]]
        # send_location's place.
        if {$opts(-location) ne ""} {
            dict lappend out extra [GeolocNode $opts(-location)] \
                [content::fallback_node http://jabber.org/protocol/geoloc]
        }
        # A card, a poll, an invitation to a meeting: its nodes
        # (the element and its XEP-0428 fallback) are content, inside an
        # OMEMO envelope with the body; its columns go on the row.
        # Its `id` is the message's; its `outside`: hints beside any encryption (a poll's <store/>).
        dict lappend out extra {*}[dict getdef $opts(-content) nodes {}]
        dict lappend out outside {*}[dict getdef $opts(-content) outside {}]
        # An encrypted sticker waits for its fallback's upload (below).
        set stickerLater [expr {$opts(-sticker) ne "" && [$self Sticker $opts(-sticker) out row]}]
        # XEP-0439's buttons (QuickWire): their lines after the words, the
        # elements and the fallback naming those lines as content.
        if {$quick ne ""} {
            lassign [QuickWire [dict get $out body] $quick] body nodes
            dict set out body $body
            dict lappend out extra {*}$nodes
        }
        set linkMeta ""
        set linkLater ""
        if {$linkPreview && $opts(-sticker) eq "" && $opts(-location) eq "" && $opts(-content) eq ""
                && $opts(-attach_ts) eq ""} {
            # While the contact is asked about once more the line may yet go
            # in the clear, where the preview goes as in any such chat.
            lassign [$self Link $opts(-body) [if {$asked && !$sealedOnly} {dict replace $out enc ""} else {set out}]] linkMeta linkLater
        }
        dict lappend out extra {*}[linkmeta::nodes $linkMeta]

        # An encrypted sticker is built later, by RetrySend once its
        # fallback's upload has answered (below), and so is a message whose
        # link preview is still being fetched, and one behind an earlier
        # send to the chat still held off the wire (Held): it goes after
        # it (FlushHeld). Nothing is encrypted for it until then.
        $message FlushHeld $opts(-chat)
        set behind [$message HeldBefore $opts(-chat) $ts]
        set built {stanza "" record "" leftOut {} profiles {}}
        set status pending
        set failReason ""
        set failText ""
        if {$barred} {
            set status failed
            set failReason $::tacky_message_sealedonly::REASON
            set failText $::tacky_message_sealedonly::WORDS
        } elseif {!$stickerLater && $linkLater eq "" && !$behind} {
            try {
                set built [$message compose wire $out]
            } trap TACKY_OMEMO_NOT_READY {emsg} {
                # Stays pending; warming kicks via encrypt side effect.
                jlog debug "send $opts(-chat): OMEMO not ready ($emsg), parking pending oid=$oid"
            } trap TACKY_OMEMO_TERMINAL {emsg eopts} {
                jlog debug "send $opts(-chat): OMEMO terminal ($emsg), marking failed oid=$oid"
                set status failed
                set failReason [TerminalReason $eopts]
                set failText $emsg
            }
        }
        set stanza [dict get $built stanza]

        set row [dict merge [dict create \
            timestamp $ts \
            chat_jid $opts(-chat) \
            from_jid $fromJid \
            from_resource $fromRes \
            body $opts(-body) \
            server_id "" \
            own_id $oid \
            origin_id $oid \
            reply_id [dict get $out reply_id] \
            reply_to [dict get $out reply_to] \
            reply_fallback [expr {[dict get $out reply_id] ne ""}] \
            thread $opts(-thread) \
            thread_parent $opts(-thread_parent) \
            raw_xml [if {$stanza ne ""} {::tacky::core::xml::write [dict get $built record]}] \
            mentions $mentions \
            server_status $status \
            encryption $encMode \
            omemo_profiles [dict get $built profiles] \
            omemo_left_out [dict get $built leftOut] \
            fail_reason $failReason \
            fail_text $failText \
            location $opts(-location) \
            attachments "" \
            sticker 0 \
            sticker_pack "" \
            sticker_pack_uri "" \
            attach_to "" \
            attached_ts 0 \
            silent $silent \
            spoiler $spoiler \
            spoiler_hint $spoilerHint \
            link_metadata $linkMeta \
            quick $quick] $row [dict getdef $opts(-content) columns {}]]

        # Nothing built: the quote is kept apart until something is (replies quote).
        set quoteEnd [dict get $out quote_end]
        if {$stanza eq "" && $quoteEnd > 0 && $opts(-sticker) eq ""} {
            $message replies keep $opts(-chat) $oid [string range [dict get $out body] 0 [expr {$quoteEnd - 1}]]
        }
        $message lobby written $opts(-chat) $oid $encMode
        set inserted [dict get [$store store [list $row]] inserted]
        set newTs [lindex $inserted 0]
        if {$opts(-attach_ts) ne ""} {
            # A caption is hidden: its media row is what changed.
            $message EmitMessagePatch $opts(-chat) [dict get $row attached_ts]
        } else {
            $client emit message <New> -jid $opts(-chat) \
                -message [lindex [$store get ids $opts(-chat) $inserted] 0]
            $message EmitTail $opts(-chat)
        }
        # Writing here means we have read what was above (ReadBySend).
        $message ReadBySend $opts(-chat) $newTs

        if {$stanza eq "" && $status eq "pending"} {
            $message Hold $opts(-chat) $oid $newTs
        }
        if {$stanza ne ""} {
            $message MarkWired $oid
            $message WriteOrFail $opts(-chat) $oid $stanza
        } elseif {$stickerLater} {
            $message RetrySend [dict create chat_jid $opts(-chat) body $opts(-body) \
                own_id $oid encryption $encMode reply_id "" reply_to ""]
        } elseif {$linkLater ne ""} {
            dict set Links $oid $linkLater
            $client linkmeta WaitFor $linkLater [mymethod LinkReady $opts(-chat) $oid]
        }
        return $newTs
    }

    # What the message OUT answers, the row at $replyTs, "" for none; in a
    # thread then its root, so a reader without threads sees where it belongs.
    method Reply {replyTs outVar} {
        upvar 1 $outVar out
        set chatJid [dict get $out chat]
        if {$replyTs eq "" && [dict get $out thread] ne ""} {
            set root [$store rowByTarget $chatJid [dict get $out thread]]
            if {$root ne ""} { set replyTs [dict get $root timestamp] }
        }
        if {$replyTs eq ""} return
        lassign [$message replies target $chatJid $replyTs] replyId replyTo quoteBody quoteEnc
        dict set out reply_id $replyId
        dict set out reply_to $replyTo
        # The quote goes out under OMEMO too: the encrypted body starts
        # with it, and its XEP-0428 fallback rides with the pointers
        # (inside the OMEMO 2 envelope; compose wire), so a reader
        # without XEP-0461 still sees what is answered. A reply in the
        # clear to an encrypted message quotes nothing of it (the app's
        # QA, BUG_89: the quote put the words, or a file's aesgcm:// URL
        # with its key, on the server); its <reply/> alone says what is
        # answered. Nor is anything quoted when there is nothing to say.
        if {$replyId ne "" && $quoteBody ne "" && ([dict get $out enc] ne "" || $quoteEnc eq "")} {
            lassign [reply::quote $quoteBody] quote end
            dict set out body $quote[dict get $out body]
            dict set out quote_end $end
        }
    }

    # A caption (internal -attach_ts, SendAttachTail and set_caption):
    # attached to our media row at that stamp by the id it is known by
    # (XEP-0367: its stanza-id in a room, else its origin-id), its row
    # folded into that one. The push hint goes beside any envelope, where
    # the push service can read it, and in the clear too since
    # 1.4.0-beta2: the caption no longer carries the sfs fallback the
    # service told a clear one by (issue #80).
    method Caption {attachTs ref mentions outVar rowVar} {
        upvar 1 $outVar out $rowVar row
        set chatJid [dict get $out chat]
        set target [$message MessageRowAt $chatJid $attachTs]
        set id [if {$target eq ""} {} elseif {[IsRoomChatJid $chatJid]} {
            dict get $target server_id
        } elseif {[dict get $target origin_id] ne ""} {
            dict get $target origin_id
        } else {
            dict get $target own_id
        }]
        # (followups send, an album sent file by file): the caption names the
        # last file's message, not the row's own.
        if {$id ne "" && $ref ne ""} { set id $ref }
        if {$id eq ""} { error "send: nothing to attach the caption to" }
        dict set row attach_to $id
        dict set row attached_ts [dict get $target timestamp]
        dict set out attach_to $id
        # Not on one that answers someone or names someone: the push
        # service pushes those, which it cannot see under encryption.
        if {[dict get $out reply_id] eq "" && ![llength $mentions]} {
            dict lappend out outside [content::no_push_node caption]
        }
    }

    # stickers send's sticker (internal: no host sends -sticker), a dict
    # {pack ID attachment ATT}: its <sticker/> and XEP-0447 share are
    # content, inside an OMEMO envelope with the body (StickerNodes);
    # the row's body is its name, the wire's its fallback.
    # In a room the <sticker/> names our bare JID (StickerJid): the
    # room's occupants cannot tell whose node the pack is on.
    #
    # 1 when it is built later, its fallback to be uploaded first.
    method Sticker {sticker outVar rowVar} {
        upvar 1 $outVar out $rowVar row
        set att [dict get $sticker attachment]
        set pack [dict get $sticker pack]
        set ownBare [jid bare [$client cget -jid]]
        dict lappend out extra {*}[StickerNodes $pack $att [StickerJid [dict get $out chat] $ownBare]]
        set row [dict merge $row [dict create attachments [list $att] sticker 1 sticker_pack $pack \
            sticker_pack_uri [if {$pack ne ""} {StickerPackUri $ownBare urn:xmpp:stickers:0 $pack}]]]
        # The fallback a reader without XEP-0449 draws (StickerFallbackWire):
        # in the clear the picture's own url, as body and OOB; under OMEMO
        # an aesgcm:// copy, uploaded first (PrepareStickerFallback), with
        # RetrySend sending the row once it is there.
        if {[dict get $out enc] ne ""} { return 1 }
        lassign [StickerFallbackWire $att [dict get $out body] 1] body nodes
        dict lappend out extra {*}$nodes
        # The url stands for the whole body, a reply's quote with it:
        # a sticker answers by its <reply/> alone, as a retry's does
        # (compose row), never by a quote span over the url.
        if {$body ne [dict get $out body]} { dict set out quote_end 0 }
        dict set out body $body
        return 0
    }

    # XEP-0511: a preview of the body's first https link, under
    # `link_previews` `always` (linkmeta ForSend): content, inside an
    # OMEMO 2 envelope with the body. One still being fetched holds the
    # stanza (LinkReady, SEND_WAIT_MS at most) unless the send is
    # a reply (whose quote a rebuild would lose): that goes with what is
    # at hand. Nothing is fetched for a send that could not
    # carry it -- fetching tells the site our address -- so under OMEMO
    # only when the recipients would get an OMEMO 2 envelope (omemo
    # CarriesContent): not under 0.3 alone, nor while the chat's keys
    # are still to come. A secret chat or an encrypted Matrix one went
    # its own way above, with no preview.
    #
    # {METADATA LINK}: what is at hand, or the link that is waited for.
    method Link {body out} {
        set chatJid [dict get $out chat]
        if {![$client has linkmeta] || ([dict get $out enc] ne ""
                && ([catch {$client [$message sealing sealerOf $chatJid] CarriesContent $chatJid} c] || !$c))} {
            return {"" ""}
        }
        set fs {}
        catch {set fs [$client linkmeta ForSend $body]}
        switch -- [lindex $fs 0] {
            ready { return [list [lindex $fs 1] ""] }
            wait { if {[dict get $out reply_id] eq ""} { return [list "" [lindex $fs 1]] } }
        }
        return {"" ""}
    }

    # A sent row's XEP-0511 preview is there ($lms, {} for none: failed, or
    # the wait was over): kept on the row and drawn, then the row goes as
    # any held row does (RetrySend), if it is still pending and not on the
    # wire (a flush may have sent it without the preview meanwhile).
    method LinkReady {chatJid oid lms} {
        dict unset Links $oid
        # A private chat may have moved meanwhile (pmchats move).
        if {[$message HeldIn $oid] ne ""} { set chatJid [$message HeldIn $oid] }
        set row [$store rowByOwnId $chatJid $oid]
        if {$row eq "" || [dict get $row server_status] ne "pending" || [$message IsWired $oid]} return
        set lms [linkmeta::still_in $lms [dict get $row body]]
        if {[llength $lms]} {
            $store setLinkMetadata $chatJid [dict get $row timestamp] $lms
            $message EmitMessagePatch $chatJid [dict get $row timestamp]
        }
        $message RetrySend $row
    }

    method linkOf {oid} { dict getdef $Links $oid "" }
    method linkGone {oid} { dict unset Links $oid }

    # A location share (XEP-0080 User Location): a <geoloc/> in the message
    # with lat, lon, accuracy and text, and a geo: URI (RFC 5870, the
    # accuracy as its u=) as the body every other client shows -- the body
    # Conversations sends alone. It goes the way `send` does (stored first,
    # inside the OMEMO envelope in an encrypted chat, retried with its
    # <geoloc/>), and its row carries content type `location` {lat lon
    # accuracy text}. Answers the row's timestamp, as `send` does.
    method send_location {args} {
        set loc [dict create]
        # A name and an address: the
        # XEP-0080 <description/> and <text/>, and the body "Name, Address"
        # over the geo: URI.
        foreach {k lo hi} {lat -90 90 lon -180 180} {
            set v [dict getdef $args -$k ""]
            if {![string is double -strict $v] || [catch {expr {double($v)}} v]
                    || $v != $v || $v < $lo || $v > $hi} {
                error "message send_location: -$k must be decimal degrees in $lo..$hi"
            }
            dict set loc $k $v
        }
        set acc [dict getdef $args -accuracy ""]
        if {$acc ne ""} {
            if {![string is double -strict $acc] || [catch {expr {double($acc)}} acc]
                    || $acc != $acc || $acc < 0 || $acc > 1e9} {
                error "message send_location: -accuracy must be metres, 0 or more"
            }
        }
        dict set loc accuracy $acc
        set address [string range [string trim [dict getdef $args -address ""]] 0 255]
        set text [string trim [dict getdef $args -text ""]]
        dict set loc text [if {$address ne ""} {string cat $address} else {string cat $text}]
        set name [string range [string trim [dict getdef $args -name ""]] 0 255]
        if {$name ne ""} { dict set loc description $name }
        $self send -acc [dict get $args -acc] -chat [dict get $args -jid] \
            -body [LocationBody $loc] -location $loc -silent [dict getdef $args -silent 0] \
            -require_encryption [dict getdef $args -require_encryption 0]
    }

    # A contact card (https://ns.another.im/contact/0, docs/protocol/contact-0.md, since
    # 1.1.5; reserved at 0.9.9-alpha6): a <contact/> with the JID, name and
    # phones, inside the OMEMO envelope in an encrypted chat, and its
    # fallback body. Its row carries content type `contact` {jid name tel}.
    # Answers the row's timestamp, as `send` does.
    method send_contact {args} {
        set card [content::contact_card [dict getdef $args -contact_jid ""] \
            [dict getdef $args -name ""] [dict getdef $args -tel {}]]
        if {$card eq ""} { error "message send_contact: a card names a JID or a phone" }
        $self send -chat [dict get $args -jid] -body [content::contact_body $card] \
            -silent [dict getdef $args -silent 0] -require_encryption [dict getdef $args -require_encryption 0] \
            -content [dict create nodes [list [content::contact_node $card] \
                [content::fallback_node https://ns.another.im/contact/0]] columns [dict create contact $card]]
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_sending { namespace path [list ::tacky_message {*}[namespace path]] }
