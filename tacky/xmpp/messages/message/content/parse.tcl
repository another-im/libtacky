# What a <message> says, read into the row it is stored as: the message
# module's part `parse`. Each element a message may carry has a file here
# that reads it; this one says in which order they are read, what of the
# body each takes away, and what a row shows when two of them speak of the
# same words.
#
#   message MSGNODE -chat_jid J -timestamp US -server_id S ?-own_id O?
#           ?-origin_id O?     the row's dict, or "" for a stanza that shows
#                              nothing (a control type, a bodyless payload)
#
# MSGNODE is as it is read: opened, when it came sealed. The ids are
# message.tcl ExtractEnvelopeIds's.
#
# Offsets: a mention and a span index the body the row keeps. They are read
# against the body as sent and moved by what was cut from it (CUT, the
# spans reply::fallback_ranges gives). Where the row's body is then other
# words than the sender's own, they are dropped: a host would mark the
# wrong ones.
#
# It keeps nothing itself, but reading a message is not without effects.
# Three things are done on the way, all of them the message module's:
#   chatthreads titled      a <subject/> in a thread is written as its title
#   ExpectAttachmentHashes  the file module remembers the hashes a share
#                           names, to check the bytes by when they come
#   FetchThumbnails         a thumbnail the message only names may be asked
#                           of its sender, at once or when the archive's
#                           walk has settled
# What it asks of the module besides, and changes nothing by:
#   who     OccupantIdOf, resolveSender, ServiceFromChat; callanswers inviter
#   words   MessageMentions, MentionsMe, replies text, ReceivedLinks
#   calls   callanswers inCall
# and of others: muc OwnEvent, polls ParsePoll and FallbackBody.

tacky::type tacky_message_parse {
    option -client -readonly yes
    option -message -readonly yes

    variable client
    variable message

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
    }

    method message {msgNode args} {
        set chatJid [dict get $args -chat_jid]
        set ownId [dict getdef $args -own_id ""]
        set originId [dict getdef $args -origin_id ""]
        set rawFrom [xsearch $msgNode -get @from]
        set inRoom [IsRoomChatJid $chatJid]
        # A MUX room's membership event (muc OwnEvent): a notice
        # row with no sender, kept under the event's stanza-id so its live
        # copy and the archive's are one row; ours, none.
        set membership ""
        if {$inRoom} {
            set membership [$client muc OwnEvent [regsub {\?join$} $chatJid {}] $msgNode]
            if {[dict getdef $membership own 0]} { return "" }
        }

        # The words.
        lassign [reply::parse $msgNode] replyId replyTo
        lassign [$self Thread $chatJid $msgNode [dict getdef $args -timestamp 0]] thread threadParent
        set quick [ParseQuick $msgNode $inRoom]
        set wireBody [xsearch $msgNode body -get body]
        lassign [$self Body $chatJid $msgNode $wireBody $replyId $replyTo $quick] \
            body cut quoteCut quoteOnly
        set mentions [$message MessageMentions $chatJid $msgNode $wireBody $cut]

        # The files: before it is asked whether this is a message at all,
        # since a share may come with no body.
        set occupantId [$message OccupantIdOf $msgNode]
        set attachments [$message ExpectAttachmentHashes $chatJid \
            [HashAuthorKey $chatJid $rawFrom $occupantId] [ExtractAttachments $msgNode $body]]
        set attachments [$message FetchThumbnails $chatJid $msgNode $args $attachments]
        set attachTo [CaptionOf $msgNode $body $attachments]

        # What a row shows beside its words, or, when it came with none, by
        # words of ours.
        set stored $msgNode
        set inviteState ""
        set invitesUs 0
        set invite [ParseInvite $msgNode]
        if {$invite ne ""} {
            set invitesUs [dict get $invite relayed]
            set invite [RoomInvite $chatJid $invite]
            # Never the body that came with it: a server writes the room's
            # password into the one it relays (ejabberd: "..., the password
            # is 'P'"), and a stored body is what the host previews and
            # notifies with. The password stays in the invite's fields
            # alone, for accept_invite; nor is it in the XML view.
            set body [InviteBody $invite $ownId]
            set stored [RedactInvitePassword $msgNode [dict get $invite password]]
        } else {
            lassign [$self CallInvite $chatJid $msgNode $ownId] invite inviteState ours
            if {$invite ne ""} {
                set invitesUs [expr {!$ours}]
                if {$body eq ""} { set body [CallBody $invite $ours] }
            } elseif {[$client has meetings]} {
                set invite [$self MeetingInvite $chatJid $msgNode $ownId [dict get $args -server_id]]
                if {$invite ne "" && $body eq ""} { set body [meetings::fallback_text $invite] }
            }
        }
        # A shared place (XEP-0080, or a geo: URI for a body), a contact
        # card (https://ns.another.im/contact/0), a poll
        # (urn:fluux:poll:0): one that came with no words shows its geo:
        # URI, its fallback text.
        set location [ParseLocation $msgNode $body]
        if {$location ne "" && $body eq ""} { set body [GeoUri $location] }
        set contact [content::parse_contact $msgNode]
        if {$contact ne "" && $body eq ""} { set body [content::contact_body $contact] }
        set poll ""
        if {[$client has polls]} { set poll [$client polls ParsePoll $msgNode] }
        if {$poll ne "" && $body eq ""} { set body [$client polls FallbackBody $poll] }
        # Hidden links and spoilers, and XEP-0394 markup, kept together:
        # RowToDict hands the first to the host as `spans` and draws the
        # second into `styled`.
        set spans [concat [content::parse_spans $msgNode $wireBody $cut] \
            [content::parse_markup $msgNode $wireBody $cut]]
        lassign [$self Service $chatJid $msgNode $body] notice serviceCall body
        lassign [$self Sticker $chatJid $msgNode $body $attachments] sticker stickerPack stickerUri

        # Whether there is anything to show. A row the peek keeps sealed
        # (omemo_sealed, Open) is a message whatever stands beside its
        # empty body (the chat state or the receipt request a sender writes
        # beside the ciphertext): what it says is not known yet.
        if {$membership ne ""} {
            set notice $membership
        } elseif {([ClassifyMessage $msgNode $body] ne "message" || $quoteOnly && $body eq "")
                && [llength $attachments] == 0 && ![dict exists $msgNode omemo_sealed]} {
            return ""
        }

        # Words that only stand in for the files or for what is forwarded.
        lassign [ShareWords $msgNode $attachments $sticker $cut $body $mentions $spans] \
            body mentions spans
        lassign [$self Forward $msgNode $attachments $body $mentions $spans] \
            forward body mentions spans

        # Who sent it, and how it came. A membership notice is the room's,
        # as a plain room's is: no sender.
        set fromJid [NormalizeAuthorJid $chatJid $rawFrom]
        set fromRes [SplitFromResource $chatJid $rawFrom]
        if {$membership ne ""} {
            set fromJid ""
            set fromRes ""
            set occupantId ""
        }
        # The lock on a peer's message: what was opened here. The XEP-0380
        # marker is a hint in the clear that anyone can put beside a plain
        # body, so it is not read. `unreadable:NAMESPACE` is a message
        # sealed by a method we have not (tacky_omemo put a notice in its
        # place); no lock.
        set encryption [OpenedBy $msgNode]
        if {$encryption eq ""} { set encryption [dict getdef $msgNode unreadable ""] }

        dict create \
            timestamp  [dict get $args -timestamp] \
            chat_jid   $chatJid \
            from_jid   $fromJid \
            from_resource $fromRes \
            body       $body \
            server_id  [dict get $args -server_id] \
            own_id     $ownId \
            origin_id  $originId \
            wire_id    [WireId $chatJid $msgNode $ownId $originId] \
            occupant_id $occupantId \
            reply_id   $replyId \
            reply_to   $replyTo \
            thread     $thread \
            thread_parent $threadParent \
            raw_xml    [::tacky::core::xml::write $stored] \
            attachments $attachments \
            forward    $forward \
            server_status "" \
            encryption $encryption \
            sender_fp  [dict getdef $msgNode sender_fp ""] \
            omemo_profiles [dict getdef $msgNode omemo_profile ""] \
            mentions_me [$self NamesUs $chatJid $msgNode $body $ownId $mentions $replyId $invitesUs] \
            mentions   $mentions \
            invite     $invite \
            invite_state $inviteState \
            location   $location \
            sticker    $sticker \
            sticker_pack $stickerPack \
            sticker_pack_uri $stickerUri \
            unstyled   [expr {[llength [xsearch $msgNode unstyled -ns urn:xmpp:styling:0]] > 0}] \
            attach_to  $attachTo \
            contact    $contact \
            poll       $poll \
            spans      $spans \
            link_metadata [$message ReceivedLinks $msgNode $body] \
            notice     $notice \
            call       $serviceCall \
            quick      $quick \
            reply_fallback $quoteCut \
            {*}[SpoilerColumns $msgNode] \
            {*}[ParsedJinglepub $msgNode]
    }

    # ---- the words ----------------------------------------------------

    # {thread parent}: the XEP-0201 thread the message is in and the one it
    # branched from, any client's id as it came (chatthreads.tcl says which
    # ids a thread opened here uses). A <subject/> in a thread names it.
    method Thread {chatJid msgNode ts} {
        set thread [string trim [xsearch $msgNode thread -get body]]
        if {$thread eq ""} { return {"" ""} }
        if {[llength [xsearch $msgNode subject]]} {
            $message chatthreads titled $chatJid $thread $ts [xsearch $msgNode subject -get body]
        }
        list $thread [xsearch $msgNode thread -get @parent]
    }

    # The body a row keeps of the one sent, without the words that stand in
    # for what the row has apart, for a reader that does not know it: every
    # XEP-0428 fallback that names a part of the body is applied here, but a
    # share's and a forward's (ShareWords, Forward).
    # {body cut quoteCut quoteOnly}: CUT is what went (spans of the body as
    # sent); quoteCut 1 when a reply's quote is among it (the row's
    # reply_fallback: a host then strips no quote lines of its own);
    # quoteOnly 1 when the sender says the quote was all there is.
    method Body {chatJid msgNode wireBody replyId replyTo quick} {
        set body [StripOtrTag $wireBody]
        set cut {}
        set quoteCut 0
        set quoteOnly 0
        set oob [HasOobAttachment $msgNode]
        set standIns {}
        # XEP-0461: the quote of what is replied to.
        if {$replyId ne ""} { lappend standIns urn:xmpp:reply:0 }
        # https://ns.another.im/spans/0: a hidden link's " (url)".
        if {[llength [xsearch $msgNode spans -ns https://ns.another.im/spans/0]]} {
            lappend standIns https://ns.another.im/spans/0
        }
        # XEP-0439: the buttons, as lines of text.
        if {$quick ne ""} { lappend standIns urn:xmpp:tmp:quick-response }
        # XEP-0066: the url a sender put in the body for a reader without OOB
        # (Fluux: "caption\nurl") is no caption where it is our attachment.
        if {$oob} { lappend standIns jabber:x:oob }
        if {[llength $standIns]} {
            set cut [reply::fallback_ranges $msgNode $body $standIns]
            set left [reply::strip_ranges $body $cut]
            if {$replyId ne "" && [llength [reply::fallback_ranges $msgNode $body urn:xmpp:reply:0]]} {
                set quoteCut 1
            }
            if {$quick ne "" && [llength $cut]} {
                # The words above the buttons, without the blank line
                # between them; none at all is a message of buttons alone.
                set body [string trimright $left]
            } elseif {[string trim $left] ne "" || $body eq ""} {
                set body $left
            } elseif {[reply::fallback_explicit $msgNode]} {
                # A named span that would leave nothing is the sender's
                # count gone wrong, not a reply with no words (ReplyBody):
                # the body stays whole, and the mentions index it whole.
                set cut {}
                set quoteCut 0
            } else {
                # A fallback naming no span says there is nothing but the
                # quote, and that is so.
                set body $left
                set quoteOnly 1
            }
            # Without the line break before the url (at the end alone, so
            # no offset moves).
            if {$oob && [llength $cut]} { set body [string trimright $body] }
        }
        # A quote of the replied-to message still at the start: one the
        # sender did not mark (a client without XEP-0428), or put in a
        # second time after the one it marked. The banner shows it, so it
        # goes too, and only where it is how that message's text begins
        # (reply::echo_len): any other quote is the sender's words.
        if {$replyId ne "" && $quick eq "" && !$quoteOnly} {
            set n [reply::echo_len $body [$message replies text $chatJid $replyId $replyTo]]
            if {$n > 0} {
                set cut [reply::add_range $cut [reply::unmap_offset $cut 0] \
                    [expr {[reply::unmap_offset $cut [expr {$n - 1}]] + 1}]]
                set body [string range $body $n end]
                set quoteCut 1
            }
        }
        list $body $cut $quoteCut $quoteOnly
    }

    # The words of a message with files, or of a sticker, less what only
    # stands in for them: {body mentions spans}.
    proc ShareWords {msgNode attachments sticker cut body mentions spans} {
        if {[llength $attachments]} {
            # The body of a share that says it is the url's stand-in is no
            # caption. attachment_caption catches the plain case where the
            # body *is* the attachment's url; this is the encrypted one,
            # where the body names the ciphertext and the attachment the
            # aesgcm:// form, and the two never compare equal.
            if {[sfs_fallback_is_whole_body $msgNode] || [IsP2pFallbackBody $attachments $body]} {
                set body ""
                set mentions {}
                set spans {}
            } elseif {![llength $cut]} {
                # An album's body (send_album): the caption, then the urls
                # marked by range as the shares' stand-in.
                set urls [reply::fallback_ranges $msgNode $body urn:xmpp:sfs:0]
                if {[llength $urls]} { set body [string trim [reply::strip_ranges $body $urls]] }
            }
        }
        # A sticker's stand-in (StickerFallbackWire: the picture's url, or
        # under OMEMO its aesgcm:// copy's, which holds a key) is no caption
        # either: its row's body is the sticker's name, the share's <desc/>,
        # as a sticker sent with its name for a body has.
        if {$sticker && ([sfs_fallback_is_whole_body $msgNode]
                || [sfs_fallback_is_whole_body $msgNode urn:xmpp:stickers:0])} {
            set body [string trim [dict getdef [lindex $attachments 0] desc ""]]
            set mentions {}
            set spans {}
        }
        list $body $mentions $spans
    }

    # XEP-0297 as a forward the user sees: {forward body mentions spans}.
    # The outer body is a stand-in, the inner message what was forwarded.
    method Forward {msgNode attachments body mentions spans} {
        set fwd [lindex [xsearch $msgNode forwarded -ns urn:xmpp:forward:0] 0]
        set inner [if {$fwd ne ""} { xsearch $fwd message -get node }]
        if {$inner eq ""} { return [list "" $body $mentions $spans] }
        set innerBody [xsearch $inner body -get body]
        if {$innerBody ne ""} {
            set body $innerBody
            set mentions {}
            set spans {}
        } elseif {$body ne ""} {
            # No words inside: Dino's forward of a file puts the share on
            # the inner message only, and its own stand-in line ahead of
            # the url outside. The marked part goes; what is left is a
            # caption, unless it is only the share's url.
            set ranges [reply::fallback_ranges $msgNode $body urn:xmpp:forward:0]
            if {[llength $ranges]} {
                set body [string trim [reply::strip_ranges $body $ranges]]
                set mentions {}
                set spans {}
                foreach a $attachments {
                    if {$body eq [dict getdef $a url ""]} { set body ""; break }
                }
            }
        }
        list [ForwardHeader $fwd $inner] $body $mentions $spans
    }

    # ---- what stands beside them ---------------------------------------

    # The invite a row keeps of ParseInvite's. A direct one from a room's
    # occupant (a private message) comes from room/nick, whose bare JID is
    # the room's, not the person's: nobody is named.
    proc RoomInvite {chatJid invite} {
        set relayed [dict get $invite relayed]
        dict unset invite relayed
        if {!$relayed && [string match */* $chatJid]} { dict set invite inviter "" }
        return $invite
    }

    # An invite to a call: {invite state ours}, {"" "" 0} for none. One of
    # our own (echoed by the room, or a carbon) is a call we are in when
    # this device is in it (joined); another device's is a call answered
    # elsewhere; and one this device sent while not in the call (groupcall
    # invite, which needs no media) waits as any other.
    method CallInvite {chatJid msgNode ownId} {
        set invite [ParseCallInvite $msgNode]
        if {$invite eq ""} { return {"" "" 0} }
        set from [xsearch $msgNode -get @from]
        set ours [expr {$ownId ne "" || [dict get [$message resolveSender $chatJid $msgNode] is_own]}]
        dict set invite inviter [$message callanswers inviter $chatJid $from]
        # Marked when it came in the clear: our accept, reject and left then
        # answer it in the clear (groupcall InviteClear). The invite told
        # the room and the call already, and a peer with OMEMO 0.3 alone
        # cannot read a sealed one.
        if {[OpenedBy $msgNode] eq ""} { dict set invite clear 1 }
        set state ""
        if {$ours} {
            if {[$message callanswers inCall [dict getdef $invite room ""]]} {
                set state joined
            } elseif {$from ne [$client cget -jid]} {
                set state elsewhere
            }
        }
        list $invite $state $ours
    }

    # An invitation to a meeting (XEP-0483), as meetings.tcl took it.
    method MeetingInvite {chatJid msgNode ownId serverId} {
        if {![llength [xsearch $msgNode invite -ns urn:xmpp:call-invites:0]]} { return "" }
        set ours [expr {$ownId ne "" || [dict get [$message resolveSender $chatJid $msgNode] is_own]}]
        $client meetings RowInvite $chatJid $msgNode $ours $serverId
    }

    # A service message (https://ns.another.im/service/0), which only the
    # chat itself may send: {notice call body}, a call's record or a notice,
    # with words of ours when it came with none.
    method Service {chatJid msgNode body} {
        set service [content::parse_service $msgNode]
        if {$service eq "" || ![$message ServiceFromChat $chatJid [xsearch $msgNode -get @from]]} {
            return [list "" "" $body]
        }
        if {[dict get $service kind] eq "call"} { return [list "" [ServiceCall $service] $body] }
        set notice [dict merge [dict create type service text $body] $service]
        if {$body eq ""} { set body [content::service_body $service] }
        list $notice "" $body
    }

    # A share with a <sticker/> beside it: {1 pack uri}, else {0 "" ""}. The
    # uri says where the pack is: on the <sticker/>'s jid, else the sender's
    # as callanswers' inviter reads it (the chat's in a 1:1, the real JID a room
    # vouches for); "" when neither is known.
    method Sticker {chatJid msgNode body attachments} {
        lassign [ParseSticker $msgNode $body $attachments] sticker pack jid node
        set uri ""
        if {$sticker && $pack ne ""} {
            if {$jid eq ""} { set jid [$message callanswers inviter $chatJid [xsearch $msgNode -get @from]] }
            if {$jid ne ""} { set uri [StickerPackUri $jid $node $pack] }
        }
        list $sticker $pack $uri
    }

    # ---- the envelope --------------------------------------------------

    # The id attribute of a one-to-one or private message that is neither
    # its origin-id nor ours, or "": XEP-0424 5.2 has a one-to-one
    # retraction name it, and a correction or a reaction may, so the row
    # keeps it to be found by (messagestore DirectTargetTs). A room's
    # messages are named by the room's stanza-id.
    proc WireId {chatJid msgNode ownId originId} {
        if {$ownId ne "" || [IsRoomChatJid $chatJid]} { return "" }
        set id [xsearch $msgNode -get @id]
        if {$id eq $originId} { return "" }
        return $id
    }

    # Whether the message names us, as far as alerting goes: in a room's
    # chat an invite the room relayed to us or someone else's to a call
    # (INVITESUS); what the room's service sent us because it does (mux.tcl
    # MentionCopy); else its mentions, its reply and its words (MentionsMe).
    method NamesUs {chatJid msgNode body ownId mentions replyId invitesUs} {
        if {$ownId eq ""} {
            if {$invitesUs && [IsRoomChatJid $chatJid]} { return 1 }
            if {[dict getdef $msgNode mentions_us 0] && $body ne ""} { return 1 }
        }
        $message MentionsMe $chatJid $body $ownId [jid resource [xsearch $msgNode -get @from]] \
            $mentions $replyId
    }
}
# The message module's own procs (OpenedBy) by their bare names.
namespace eval ::tacky_message_parse { namespace path [list ::tacky_message {*}[namespace path]] }

# A <body> is a "message", an empty one too: the sender sent a message,
# and the recipient learns it came. A stanza with no text is a control type
# (receipt/marker/chatstate/reaction) when it carries one, even beside an
# empty <body/>; with neither it is "" (e.g. a decrypted keytransport, which
# omemo.tcl synthesises with no <body> at all). Only "message" is stored;
# the rest are not rows (a receipt or marker from the archive was applied
# by Classify already). $body is the text to show, which may stand in for a
# missing <body> (an invite's, a call's).
proc ClassifyMessage {msgNode body} {
    if {$body ne ""} { return message }
    foreach {kind ns} {
        receipt   urn:xmpp:receipts
        marker    urn:xmpp:chat-markers:0
        chatstate http://jabber.org/protocol/chatstates
        reaction  urn:xmpp:reactions:0
    } {
        if {[llength [xsearch $msgNode * -ns $ns]] > 0} { return $kind }
    }
    if {[HasBody $msgNode]} { return message }
    return ""
}

# Whether a <message> carries a <body> element, empty or not.
proc HasBody {msgNode} {
    expr {[llength [xsearch $msgNode body]] > 0}
}
