# outside.tcl - what may stand beside a ciphertext and still be read.
#
# Procs without state, of omemo.tcl's namespace: which outer children of a
# sealed message are the server's or a signal, which OMEMO 0.3 may carry
# there, and what is left of a share. openpgp.tcl judges by the same.

namespace eval ::xmpp::client::omemo {
    # What may stand beside the ciphertext and still be read off the decrypted
    # message (SynthesisePlain). SERVER_SIDE is the server's side of a stanza,
    # which no envelope can carry and which inside one would be the sender's
    # claim about the server. PEER_SIGNALS have no content of their own
    # (receipts, markers, chat states). Everything else is content, and comes
    # from the envelope or not at all.
    # https://ns.another.im/hints/0's <silent/> and XEP-0334's proposed
    # <no-notify/> are the servers' too (docs/protocol/hints-0.md): a push
    # service decides by them, so they stand beside the ciphertext, and one
    # inside an envelope is not read. https://ns.another.im/silent/0 is the
    # old name, read until the release after 1.4.0; remove then.
    variable SERVER_SIDE {
        urn:xmpp:hints                        {store no-store no-permanent-store no-copy no-notify}
        https://ns.another.im/hints/0         silent
        https://ns.another.im/silent/0        silent
        urn:xmpp:sid:0                        {stanza-id origin-id}
        urn:xmpp:delay                        delay
        urn:xmpp:occupant-id:0                occupant-id
        http://jabber.org/protocol/muc#user   x
        http://jabber.org/protocol/address    addresses
        urn:xmpp:carbons:2                    private
    }
    # XEP-0466's <ephemeral/> (the message's timer) is read from either
    # side. Section 5: "When using with encryption mechanisms that include
    # an encrypted wrapper such as OpenPGP for XMPP (XEP-0373) or Stanza
    # Content Encryption (XEP-0420), this element SHOULD be placed in the
    # wrapper", so one inside a :2 envelope is the sender's word and wins.
    # 0.3 has no wrapper, so a 0.3 message carries it beside the ciphertext
    # (and so does a double envelope, for its 0.3 reader; ephemeral.tcl), and
    # the outer one is read when the envelope has none.
    # Outside, the server could add or strip it: it can delete the message
    # sooner or keep it, which it could do by withholding or keeping the
    # stanza anyway; it never reaches the words.
    variable EITHER_SIDE {
        urn:xmpp:ephemeral:0                  ephemeral
    }
    variable PEER_SIGNALS {
        urn:xmpp:receipts                     {request received}
        urn:xmpp:chat-markers:0               {markable received displayed acknowledged}
        http://jabber.org/protocol/chatstates {active composing paused inactive gone}
    }
    # 0.3 has no envelope: it encrypts the body text alone, so a correction, a
    # reply or a thread can only be signalled beside the ciphertext, where
    # every 0.3 client puts them (message.tcl BuildMessageStanza). They are
    # kept for that profile alone: pointers, not content, the body still the
    # ratchet's and ParseCorrection holding the pointer to the peer's own
    # messages. Anything else that adds to what the ratchet covered (a
    # fallback span over the text but a reply's quote) is dropped even here.
    #
    # A reaction and a retraction too (issue 75): 0.3 has nowhere else for
    # them, and Conversations and its forks (Monocles) send a 0.3 envelope
    # with the fallback text sealed and the <reactions/>, or the <retract/>
    # and its <fallback/>, beside it, as our own retraction in a 0.3 chat
    # does (changes.tcl WriteRetraction). Pointers as <replace/> is, taken
    # (LEGACY_PATCHES) only beside an envelope that opened, from the device
    # it authenticates: message.tcl's ParseReaction and RetractionAllowed
    # hold them to the sender's own reaction and own message as they do a
    # clear one, which a 1:1 chat takes anyway, and the sealed fallback
    # body is never a row (a retraction's or a reaction's verdict is no
    # message).
    # <thread/> is jabber:client, which arrives as the stream's namespace or,
    # built in-process, as none.
    #
    # A share is the other exception: a 0.3 sender puts the file in the body
    # as an aesgcm:// URL, which the ratchet covers, and its metadata (name,
    # size, a voice note's <length/>) beside the ciphertext as XEP-0385
    # SIMS, which foreign readers ignore for the body. They describe the
    # body's file and never bring one, and whoever carries the message can
    # write them: legacyShare leaves SHARE_FACTS and marks them `outside`
    # (issue #160), and there is one share, beside an aesgcm:// body alone.
    # A direct file's announcement has only XEP-0358's bare <jinglepub/>
    # beside it, naming the session whose initiate made the receiver's row
    # (message.tcl MergeP2pAnnouncement, which takes it only from the
    # device that session was with). The <fallback/> kept is an older
    # direct file's (for='urn:xmpp:sfs:0', the whole body) and a reply's
    # quote marker. And a caption's XEP-0367 <attach-to/>, which
    # anotherim-desktop (Dino) puts beside a 0.3 ciphertext with the sfs
    # fallback: a pointer, the words the ratchet's; message.tcl folds it
    # only into an encrypted media row of the same sender's device, and a
    # 0.3 pointer, like a 0.3 <replace/>, never into a row read under
    # OMEMO 2 (message.tcl SealedPatchOk, issue #98). Since
    # 1.2.3 a shared pin's <pin/> (https://ns.another.im/pin/0, chats.tcl): the id of
    # the message pinned, which is all it shows the server. Since 1.3.10 a
    # XEP-0382 <spoiler/> (spoilers.tcl ParseSpoiler): 0.3 has nowhere else for
    # it, and it veils the words; its hint is not read (since 1.5.0), as it
    # would add some.
    #
    # So a server can still, beside a 0.3 ciphertext, point the sealed words
    # at another message, thread or pin (replace, reply, attach-to, thread,
    # pin), veil them (spoiler), and make a reaction
    # or a retraction in the sender's name (LEGACY_PATCHES). Everything else
    # that ends in a row (mentions, link previews, buttons, contact cards,
    # places, polls, stickers, forwards, markup, OOB) is not in the table.
    variable LEGACY_OUTSIDE {
        urn:xmpp:message-correct:0            replace
        urn:xmpp:reply:0                      reply
        urn:xmpp:message-attaching:1          attach-to
        jabber:client                         thread
        {}                                    thread
        urn:xmpp:sfs:0                        file-sharing
        urn:xmpp:reference:0                  reference
        urn:xmpp:jinglepub:1                  jinglepub
        urn:xmpp:fallback:0                   fallback
        https://ns.another.im/pin/0                       pin
        urn:xmpp:reactions:0                  reactions
        urn:xmpp:message-retract:1            retract
        urn:xmpp:spoiler:0                    spoiler
    }
    # What of LEGACY_OUTSIDE patches another message, kept only beside a
    # ciphertext that opened (outsideOk's $opened): an unreadable envelope,
    # a duplicate or our own send coming back brings none.
    variable LEGACY_PATCHES {
        urn:xmpp:reactions:0                  reactions
        urn:xmpp:message-retract:1            retract
    }

    # What a share beside a 0.3 ciphertext may say of the body's file: what
    # our own senders put there (shares.tcl simsBare), <animation/>
    # being the kind of a clip as <length/> is a note's.
    variable SHARE_FACTS {name size media-type length animation}

    # XEP-0380's names for the methods a message may say it is encrypted with.
    variable EME_NAMES {
        urn:xmpp:otr:0                  OTR
        jabber:x:encrypted              {Legacy OpenPGP}
        urn:xmpp:openpgp:0              {OpenPGP for XMPP}
        eu.siacs.conversations.axolotl  OMEMO
        urn:xmpp:omemo:1                {OMEMO 1}
        urn:xmpp:omemo:2                {OMEMO 2}
    }
    # The longest name (characters) an unreadable notice shows of a method
    # the peer names (SynthesiseUnreadable); a longer one is cut.
    variable EME_NAME_MAX 64
    # Encrypted payloads by their element, for a sender that sends no hint.
    variable ENCRYPTED_PAYLOADS {
        urn:xmpp:openpgp:0              openpgp
        jabber:x:encrypted              x
        urn:xmpp:omemo:1                encrypted
    }

    # Whether a message has anything decryptForwarded would act on: an
    # <encrypted/> of any profile, an XEP-0380 hint, a payload of
    # ENCRYPTED_PAYLOADS, or an OTR body (ForeignEncryption). One pass over
    # its children; a message with none of them is its own plaintext, which
    # nearly every one a catch-up reads in the clear is, and it is spared
    # the half dozen searches of the two.
    proc hasSealParts {stanza} {
        variable ENCRYPTED_PAYLOADS
        foreach c [dict get $stanza children] {
            switch -- [dict get $c tag] {
                encrypted - encryption { return 1 }
                body {
                    set b [dict get $c body]
                    if {[string match {\?OTR:*} $b] || [string match {\?OTR,*} $b]} { return 1 }
                }
                default {
                    set tag [dict get $c tag]
                    dict for {pns ptag} $ENCRYPTED_PAYLOADS {
                        if {$tag eq $ptag && [dict exists $c ns] && [dict get $c ns] eq $pns} { return 1 }
                    }
                }
            }
        }
        return 0
    }

    proc inTable {table node} {
        return [expr {[dict get $node tag] in [dict getdef $table [dict get $node ns] {}]}]
    }
    # Whether an outer child of a message decrypted under $p is kept;
    # $opened 0 for a message whose ciphertext did not open to a sender's
    # device (LEGACY_PATCHES).
    proc outsideOk {node p {opened 1}} {
        variable SERVER_SIDE; variable PEER_SIGNALS; variable LEGACY_OUTSIDE; variable EITHER_SIDE
        variable LEGACY_PATCHES
        # A room's invitation or a decline of one is a message of its own,
        # never beside sealed words, which it would be shown in place of.
        if {[dict get $node tag] eq "x"} {
            foreach ch [dict get $node children] {
                if {[dict get $ch tag] in {invite decline}} { return 0 }
            }
        }
        if {[inTable $SERVER_SIDE $node] || [inTable $PEER_SIGNALS $node]
                || [inTable $EITHER_SIDE $node]} { return 1 }
        if {$p ne "legacy" || ![inTable $LEGACY_OUTSIDE $node]} { return 0 }
        if {!$opened && [inTable $LEGACY_PATCHES $node]} { return 0 }
        # A reply's fallback is taken only as a quote: without it 0.3 has
        # nowhere to mark one, and the quote stayed in the text under the
        # reply. Marked `outside` (SynthesisePlain), reply::fallback_ranges
        # cuts nothing but `>` lines at the body's start, so a forged one
        # hides no word. A retraction's marks its body as the fallback it
        # is (XEP-0424 6.1: never shown beside a <retract/> anyway).
        if {[dict get $node tag] eq "fallback"} {
            return [expr {[dict getdef [dict get $node attrs] for ""] in {
                urn:xmpp:sfs:0 urn:xmpp:reply:0 urn:xmpp:message-retract:1}}]
        }
        # A <reference/> only as a SIMS share.
        if {[dict get $node tag] eq "reference"} {
            foreach ch [dict get $node children] {
                if {[dict get $ch tag] eq "media-sharing"
                        && [dict get $ch ns] eq "urn:xmpp:sims:1"} { return 1 }
            }
            return 0
        }
        return 1
    }
    # A <file-sharing/>, or a SIMS <reference/> with its <media-sharing/>,
    # with nothing but its file's SHARE_FACTS, marked `outside`; "" when it
    # has none. No attribute either: a <reference/> could be a mention too.
    proc legacyShare {node} {
        variable SHARE_FACTS
        set attrs {}
        if {[dict get $node tag] eq "reference"} {
            set attrs {type data}
            set ms [childOf $node media-sharing]
            set in [if {$ms ne ""} { legacyShare $ms }]
        } else {
            set in [childOf $node file]
            if {$in ne ""} {
                dict set in attrs {}
                dict set in children [lmap ch [dict get $in children] {
                    if {[dict get $ch tag] ni $SHARE_FACTS} continue
                    set ch
                }]
                if {![llength [dict get $in children]]} { set in "" }
            }
            dict set node outside 1
        }
        if {$in eq ""} { return "" }
        dict set node attrs $attrs
        dict set node children [list $in]
        return $node
    }

    # What of a message from a device its owner's list does not name
    # (strays.tcl) is taken, from inside the envelope or beside it: the
    # words, how they are shown, the message or thread they answer, a file,
    # and the server's side. Everything else goes, known or not: a message
    # that is only marked may not correct, sign off, pin, invite or ask for a
    # receipt. (A correction is then a line of its own.) A <reference/> is
    # taken as a share alone, a <fallback/> as a quote's or a share's.
    variable UNLISTED_KEPT {
        jabber:client                         {body thread}
        {}                                    {body thread}
        urn:xmpp:eme:0                        encryption
        urn:xmpp:hints                        {store no-store no-permanent-store no-copy no-notify}
        https://ns.another.im/hints/0         silent
        https://ns.another.im/silent/0        silent
        urn:xmpp:sid:0                        {stanza-id origin-id}
        urn:xmpp:delay                        delay
        urn:xmpp:carbons:2                    private
        urn:xmpp:ephemeral:0                  ephemeral
        urn:xmpp:reply:0                      reply
        urn:xmpp:fallback:0                   fallback
        urn:xmpp:sfs:0                        file-sharing
        urn:xmpp:reference:0                  reference
        jabber:x:oob                          x
        urn:xmpp:spoiler:0                    spoiler
        urn:xmpp:styling:0                    unstyled
    }
    variable UNLISTED_FALLBACKS {urn:xmpp:reply:0 urn:xmpp:sfs:0 jabber:x:oob urn:xmpp:sims:1}
    # What makes a message no line of the chat: its body, if any, is words
    # for a client that does not know the element.
    variable UNLISTED_ACTS {
        urn:xmpp:reactions:0 urn:xmpp:message-retract:0 urn:xmpp:message-retract:1
        urn:xmpp:message-moderate:0 urn:xmpp:message-moderate:1 urn:xmpp:fasten:0
        urn:xmpp:jingle-message:0 urn:xmpp:call-invites:0 urn:xmpp:tm:1
        https://ns.another.im/pin/0
    }
    # Those of $children that are taken.
    proc unlistedChildren {children} {
        variable UNLISTED_KEPT; variable UNLISTED_FALLBACKS
        lmap c $children {
            if {![inTable $UNLISTED_KEPT $c]} continue
            switch -- [dict get $c tag] {
                fallback {
                    if {[dict getdef [dict get $c attrs] for ""] ni $UNLISTED_FALLBACKS} continue
                }
                reference { if {[childOf $c media-sharing] eq ""} continue }
            }
            set c
        }
    }
    # Whether one of $children says that the message is no line of the chat:
    # an element of UNLISTED_ACTS, or a fallback that covers the whole body
    # for an element that is not taken.
    proc unlistedActs {children} {
        variable UNLISTED_ACTS; variable UNLISTED_FALLBACKS
        foreach c $children {
            if {[dict get $c ns] in $UNLISTED_ACTS} { return 1 }
            if {[dict get $c tag] ne "fallback" || [dict get $c ns] ne "urn:xmpp:fallback:0"
                    || [dict getdef [dict get $c attrs] for ""] in $UNLISTED_FALLBACKS} continue
            set body [childOf $c body]
            if {$body eq "" || [dict getdef [dict get $body attrs] start ""] eq ""} { return 1 }
        }
        return 0
    }
    # What else of a message does something beside being a line of the chat.
    variable UNLISTED_DOES {
        urn:xmpp:message-correct:0            replace
        urn:xmpp:message-attaching:1          attach-to
        urn:xmpp:receipts                     received
        urn:xmpp:chat-markers:0               {received displayed acknowledged}
        urn:fluux:poll:0                      poll-closed
        urn:xmpp:webxdc:0                     x
        jabber:x:conference                   x
    }
    # Whether one of $children does something a device its owner's list does
    # not name may not do: while no list has named the device the message
    # waits for one (Unwrap). What only shows (markup, mentions, a name, a
    # preview) does not, nor a timer beside words, which is the line's own
    # until a list names the device (omemo_no_timer); a timer with no words
    # changes the chat's. Nor does a call: a phone that does not ring is
    # worse, and a ring trusts nobody.
    variable UNLISTED_CALLS {urn:xmpp:jingle-message:0 urn:xmpp:call-invites:0}
    proc unlistedWaits {children} {
        variable UNLISTED_DOES; variable UNLISTED_CALLS
        set rest [lmap c $children { if {[dict get $c ns] in $UNLISTED_CALLS} continue; set c }]
        if {[llength $rest] < [llength $children]} {
            # (The words for a client that knows no calls.)
            set children [lmap c $rest {
                if {[dict get $c tag] eq "fallback" && [dict getdef [dict get $c attrs] for ""] in $UNLISTED_CALLS} continue
                set c
            }]
        }
        if {[unlistedActs $children]} { return 1 }
        set words 0
        set timer 0
        foreach c $children {
            if {[dict get $c tag] eq "body" && [dict get $c ns] in {jabber:client ""}} { set words 1 }
            if {[dict get $c ns] eq "urn:xmpp:ephemeral:0"} { set timer 1 }
            if {[inTable $UNLISTED_DOES $c]} { return 1 }
        }
        return [expr {$timer && !$words}]
    }
    # NODE's first child of that tag, or "".
    proc childOf {node tag} {
        foreach ch [dict get $node children] {
            if {[dict get $ch tag] eq $tag} { return $ch }
        }
        return ""
    }
}
