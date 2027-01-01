if 0 {
    tacky_message_compose - the stanza of a message of ours: the message
    module's part `compose`.

    One builder makes every line, file, album, forward and correction, the
    first time and each time after, so that what a message says does not hang
    on when it leaves. It is given the message as a dict, MESSAGE below; a row
    that goes out again is read into one by `row`.

    What may be sealed is put in one of three places. An OMEMO 2 or OpenPGP
    envelope has everything that is the message's own. OMEMO 0.3 seals the
    body alone, so what its readers need stands beside it, and what they must
    not learn the server of is left out. A double envelope has both.

                                   in the    in an      beside a 0.3
                                   clear     envelope   ciphertext
      origin-id, the mark of a room's private message, <store/>, `outside`:
                                   beside everything, always
      correction, reply and its quote's mark, thread, attach-to, spoiler
                                   yes       inside     yes
      <active/>, receipt and marker requests
                                   yes       inside     yes
      `extra`: a forward, a place, a card, mentions, buttons, a preview
                                   yes       inside     left out
      the share: a file up         OOB,      XEP-0447   its metadata by a
                                   SIMS,     with       setting, else nothing
                                   0447      XEP-0448
        a file sent directly       0447      0447       the session's id
      the timer (XEP-0466)         at the write (WriteOrFail), but inside
                                   where there is an envelope

    The face:
      wire MESSAGE            {stanza record leftOut profiles}: what goes on
                              the network, the same in words for the row's
                              raw_xml, whom a room's OMEMO leaves out and the
                              versions it went under. Raises
                              TACKY_OMEMO_NOT_READY (wait for keys) or
                              TACKY_OMEMO_TERMINAL; never answers a stanza in
                              the clear for a message that is to be sealed
      record MESSAGE          the words alone, for a row whose wire stanza is
                              not built yet: nothing is encrypted
      row CHAT MSG ROW ENC    a stored row as a MESSAGE, "" while it waits for
                              something of its own
      build wire|readable ..  the first two by position, for the suites

    MESSAGE, a dict; the first six are always there:
      chat, to, type          the chat, the address it is sent to, chat or
                              groupchat
      id                      origin id, the row's own_id; the echo and the
                              ack come back under it
      enc                     omemo, openpgp or ""
      body                    the words, for a reply its quote before them
      reply_id, reply_to      XEP-0461: what it answers and who wrote that
      quote_end               the length of the quote in the body (XEP-0428)
      replace_id              XEP-0308: the message it corrects
      oob                     XEP-0066: a share's url, in the clear alone
      share                   a file, the dict of a row's attachment
      extra                   nodes that are the message's own content. Never
                              beside a ciphertext: what they say is exactly
                              what is being encrypted; a 0.3 reader has the
                              stand-in body
      thread, thread_parent   XEP-0201
      attach_to               XEP-0367: the message a caption belongs to
      nobody 1                no <body/> at all, in the clear alone (an
                              album's announcement, a vote)
      outside                 nodes beside any encryption (the hints)
      fallback_body           the body beside a ciphertext in place of omemo's,
                              which "" leaves as it is
      spoiler                 XEP-0382: its hint, "" for none
      sealed_only 1           encrypted or not at all (sealedonly.tcl), as a row
                              held so is without it: of what 0.3 leaves beside
                              its ciphertext, no words of the writer's
      eph_ttl                 XEP-0466: the timer, else the row's or the chat's

    Asked of the module: sealing (what may go in the clear, who seals), lobby,
    shares, replies, the announcements of albums and forwarding, stickercopy;
    AuthorIn, WantsActive, sending linkOf, DeriveAddressing.
}

tacky::type tacky_message_compose {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    typevariable NONE {reply_id "" reply_to "" quote_end 0 replace_id "" oob "" share {} extra {}
        thread "" thread_parent "" attach_to "" nobody 0 outside {}}

    method wire {msg} {
        set msg [dict merge $NONE $msg]
        $self MayGo $msg
        $self Check $msg
        if {![Encrypts [dict get $msg enc]]} {
            set stanza [$self Clear $msg]
            return [dict create stanza $stanza record $stanza leftOut {} profiles {}]
        }
        $self Sealed $msg
    }

    # Before a wire stanza of the message was built (an upload's row, which
    # RetrySend writes anew once it is) the marker is 0.3's.
    method record {msg} {
        set msg [dict merge $NONE $msg]
        $self Check $msg
        $self Clear $msg
    }

    method build {mode chatJid body oid msgType toJid encMode \
            {replyId ""} {replyTo ""} {fbEnd 0} {replaceId ""} {oobUrl ""} \
            {share {}} {extra {}} {thread ""} {threadParent ""} {more {}}} {
        set msg [dict create chat $chatJid to $toJid type $msgType id $oid enc $encMode body $body \
            reply_id $replyId reply_to $replyTo quote_end $fbEnd replace_id $replaceId oob $oobUrl \
            share $share extra $extra thread $thread thread_parent $threadParent {*}$more]
        if {$mode eq "wire"} { return [dict get [$self wire $msg] stanza] }
        $self record $msg
    }

    method Check {msg} {
        set foreign [ForeignExtra [dict get $msg extra]]
        if {$foreign ne ""} {
            return -code error -errorcode {TACKY_MESSAGE BAD_EXTRA} \
                "BuildMessageStanza: $foreign is not message content"
        }
    }

    # The last gate of them all: nothing in the clear to a MUX channel kept as
    # encrypted.
    method MayGo {msg} {
        set chatJid [dict get $msg chat]
        if {[Encrypts [dict get $msg enc]] || ![$message sealing mustEncrypt $chatJid]} return
        # Or to a room that has not said yet whether it is: the line waits to
        # hear (NOT_READY), and fails when it cannot.
        if {[$message lobby pending $chatJid]} {
            $message lobby park $chatJid [dict get $msg id]
            $client omemo ModeWait $chatJid
        }
        return -code error -errorcode {TACKY_OMEMO_TERMINAL ROOM} \
            "$chatJid is encrypted: not sent without encryption"
    }

    # What says how the message stands to others, a list each, in the order
    # they have inside an envelope: replace, reply, attach, spoiler, thread.
    method Pointers {msg} {
        set out [dict create replace {} reply {} attach {} spoiler {} thread {}]
        set replaceId [dict get $msg replace_id]
        if {$replaceId ne ""} {
            dict lappend out replace [j replace -ns urn:xmpp:message-correct:0 -id $replaceId]
        }
        set replyId [dict get $msg reply_id]
        if {$replyId ne ""} {
            dict lappend out reply [j reply -ns urn:xmpp:reply:0 \
                -to [$message AuthorIn [dict get $msg chat] [dict get $msg reply_to]] -id $replyId]
            # XEP-0428: the quote the body starts with. Its offsets index the
            # body it travels with, so under OMEMO 2 it rides inside the
            # envelope beside the cleartext it measures; under the legacy
            # profile beside the ciphertext, where legacy readers look for
            # it, and the ratchet still covers the quote itself.
            #
            # A correction of a reply names its reply again (a reader
            # that takes a correction for the whole message keeps the
            # link) and an empty quote: its words are what the composer
            # held, so a `>` line at their start is the author's own,
            # not a quote for the reader to strip.
            set end [dict get $msg quote_end]
            if {$end > 0 || $replaceId ne ""} {
                dict lappend out reply [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                    j body -start 0 -end [expr {max($end, 0)}]
                }]
            }
        }
        if {[dict get $msg attach_to] ne ""} {
            # No XEP-0428 fallback for urn:xmpp:sfs:0 (issue #80): the
            # caption is words of its own, not a restatement of the file
            # (XEP-0447 section 3), and a reader honouring XEP-0428 (Dino)
            # hid it. Builds before 1.4.0-beta2 sent one, and ParseMessage
            # still reads such a caption, which has no share to hide it for.
            dict lappend out attach \
                [j attach-to -ns urn:xmpp:message-attaching:1 -id [dict get $msg attach_to]]
        }
        # XEP-0382: the whole message a spoiler.
        if {[dict exists $msg spoiler]} {
            dict lappend out spoiler [SpoilerNode [SpoilerHint [dict get $msg spoiler]]]
        }
        set thread [dict get $msg thread]
        set parent [dict get $msg thread_parent]
        if {$thread ne ""} {
            dict lappend out thread [if {$parent ne "" && $parent ne $thread} {
                j thread -parent $parent -body $thread
            } else {
                j thread -body $thread
            }]
        }
        return $out
    }

    # The peer signals: XEP-0085's <active/> (we are here, in the
    # conversation, its section 5.1) and, to a 1:1 peer, the requests
    # for delivery and read markers (XEP-0184/0333); to a room's
    # occupants the request for read markers alone, a
    # groupchat having no receipts (XEP-0184 §5.3), in every room,
    # public ones too: it only asks, and whether an occupant answers is
    # their client's choice (ours answers private rooms alone unless
    # room_markers_public says so, RoomMarkersAllowed), so our readers
    # are counted wherever someone sends them. Not the server's
    # (XEP-0420 section 9: only its Table 2 stands outside an
    # envelope), so under OMEMO 2 they ride inside, where our reader
    # takes them too (omemo.tcl SynthesisePlain), and beside the
    # ciphertext only for a 0.3 reader, which has nowhere else to look.
    method Signals {chatJid msgType} {
        set signals {}
        if {[$message WantsActive $chatJid]} {
            lappend signals [j active -ns http://jabber.org/protocol/chatstates]
        }
        if {$msgType eq "chat"} {
            # To a full JID (a room's private chat) only what the partner's
            # caps list, or both while they are unknown (XEP-0184 §5.2:
            # SHOULD NOT request a receipt from an entity known not to
            # support it).
            lassign [$self SignalsAsked $chatJid] askReceipt askMarkers
            if {$askReceipt} { lappend signals [j request -ns urn:xmpp:receipts] }
            if {$askMarkers} { lappend signals [j markable -ns urn:xmpp:chat-markers:0] }
        } elseif {$msgType eq "groupchat"} {
            lappend signals [j markable -ns urn:xmpp:chat-markers:0]
        }
        return $signals
    }

    # What goes on the stanza before anything of the message itself: its ids.
    # The server's business, so never inside an envelope.
    method Outer {msg} {
        set oid [dict get $msg id]
        set out {}
        # XEP-0359: the id a room or an archive keeps for us is its own
        # stanza-id; the origin-id is ours, the same on every copy (the
        # echo, the carbon, the archive's), and what dedup and a peer's
        # reference hold on to. The server's business, so it stays
        # outside an OMEMO envelope (outside.tcl SERVER_SIDE).
        lappend out [j origin-id -ns urn:xmpp:sid:0 -id $oid]
        # A MUC PM (room@muc/nick, the only chat JID with a resource)
        # says so with an empty muc#user <x/> (XEP-0045 §7.5): what a
        # server goes by for its carbons and archive, and what the
        # occupant's client files it under. The server's business, so
        # never inside an envelope.
        if {[dict get $msg type] eq "chat" && [string first / [dict get $msg chat]] >= 0} {
            lappend out [j x -ns http://jabber.org/protocol/muc#user]
        }
        return $out
    }

    # The message in the clear, or its words for the record of one that is to
    # be sealed (the marker says so, and no key goes beside it).
    method Clear {msg} {
        set enc [dict get $msg enc]
        set body [dict get $msg body]
        set oob [dict get $msg oob]
        set nobody [expr {[string is true -strict [dict get $msg nobody]] && $enc eq ""}]
        set p [$self Pointers $msg]
        set nodes [list {*}[$self Outer $msg] {*}[dict get $p replace]]
        if {[Encrypts $enc]} {
            lappend nodes [j encryption -ns urn:xmpp:eme:0 -namespace [if {$enc eq "openpgp"} {
                string cat $::tacky::xmpp::client::ox::NS
            } else {
                ::xmpp::client::omemo::ns legacy
            }]]
        }
        if {!$nobody} { lappend nodes [j body -body $body] }
        lappend nodes {*}[dict get $p attach] {*}[dict get $msg outside] {*}[dict get $p reply] \
            {*}[dict get $p thread] {*}[dict get $p spoiler]
        if {$oob ne ""} {
            lappend nodes [j x -ns jabber:x:oob { j url -body $oob }]
            # XEP-0428: a body that is the url stands in for the OOB, as for
            # the XEP-0447 share below. Not an aesgcm:// one's, sent as it is.
            if {!$nobody && $body eq $oob && ![is_media_key_url $oob]} {
                lappend nodes [j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body }]
            }
        }
        lappend nodes {*}[dict get $msg extra] {*}[$self ShareInClear $msg] \
            {*}[$self Signals [dict get $msg chat] [dict get $msg type]]
        $self Stanza $msg $nodes
    }

    method Stanza {msg nodes} {
        j message -to [dict get $msg to] -type [dict get $msg type] -id [dict get $msg id] {
            foreach n $nodes { j #as-is $n }
        }
    }

    # A share outside any envelope.
    method ShareInClear {msg} {
        set share [dict get $msg share]
        if {![dict size $share]} { return {} }
        set whole [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]
        # A file sent directly (XEP-0447 with a Jingle source): the share whose
        # one source is the session, as XEP-0358's <jinglepub/>, the
        # thumbnail's bytes beside it as an upload's are, and the body as the
        # fallback -- no OOB, no SIMS, since there is no url to fetch.
        if {[dict getdef $share p2p 0]} { return [list {*}[$message shares direct $share] $whole] }
        if {[is_media_key_url [dict getdef $share url ""]]} {
            # An encrypted share without OMEMO (a host's aesgcm:// url;
            # file_never_plain's from 1.2.9 to 1.4.0-rc4): the
            # aesgcm:// body and OOB, and at most the
            # metadata a legacy OMEMO share would carry beside its
            # ciphertext (legacy_file_metadata) and, since 1.3.0, the
            # host's tiny PNG (thumb_tiny_parts: at most 32 px and 2 KiB)
            # with the original's pixel size. The key travels in the
            # clear in this same message, so a ~1 KB 32 px picture
            # leaks nothing new. Never the JPEG thumbnail, whose bytes
            # are the picture, nor the plaintext's hash, nor a XEP-0447
            # or SIMS source repeating the key. As SIMS, sourceless, not
            # a sourceless XEP-0447 (see ShareBeside): Dino
            # keeps to the body, our reader takes the body as its
            # source (ExtractSimsAttachments) and the PNG as att.thumb.
            if {[dict get $msg enc] eq ""} {
                set meta [$message shares mayTell]
                set tiny [thumb_tiny_parts [dict getdef $share thumb_png ""]]
                if {!$meta && ![llength $tiny]} { return {} }
                return [list [$message shares simsBare $share $meta $tiny]]
            }
        }
        # XEP-0385, beside the OOB rather than instead of it. A client that
        # reads SIMS gets the name, the size, the media type and the thumbnail;
        # one that does not sees the same share it always saw, which is why the
        # <body> and the OOB stay exactly as they were. The reader
        # (ExtractAttachments) prefers this one on the way back in. The file's
        # sha-256 is read once, for both <file/>s.
        dict set share sha256 [$message shares hash $share]
        # XEP-0447 beside both, for the same reason as SIMS beside the OOB: a
        # reader of this one gets the metadata and the thumbnail, everyone else
        # sees what they always saw. The <body> is the url, so XEP-0428 says so
        # to this one's readers.
        list {*}[$message shares sims $share] [$message shares sfs $share "" 1 1] $whole
    }

    # The message sealed.
    #
    # A share rides inside the envelope as XEP-0447 with its XEP-0448
    # key (OMEMO 2 only; the legacy profile has no envelope, and its
    # readers take the aesgcm:// body). The pointers ride inside too,
    # which is where XEP-0420 puts them and the only place a reader
    # following it takes them from (omemo.tcl's SynthesisePlain, ours
    # included). Under the legacy profile `encrypt` leaves the extras
    # out, and the pointers go beside the ciphertext instead -- the
    # one place a legacy reader looks, which is every legacy client's
    # convention and this module's on the way in. So does the share's
    # metadata (ShareBeside). A double envelope (a peer
    # with a device on the legacy list alone, sealer.tcl encrypt_message)
    # has them in both places: inside for the :2 readers, who take
    # nothing from beside the ciphertext, and beside it for the
    # legacy ones.
    method Sealed {msg} {
        set enc [dict get $msg enc]
        set openpgp [expr {$enc eq "openpgp"}]
        set body [dict get $msg body]
        set chatJid [dict get $msg chat]
        set p [$self Pointers $msg]
        set signals [$self Signals $chatJid [dict get $msg type]]
        # <thread/> is jabber:client, which a child of <message/> inherits on
        # the wire; inside a XEP-0420 envelope every payload names its
        # namespace, so the copy that goes there says so.
        set inside [list {*}[$self ShareInside $msg] {*}[dict get $msg extra] {*}[dict get $p replace] \
            {*}[dict get $p reply] {*}[dict get $p attach] {*}[dict get $p spoiler] \
            {*}[lmap n [dict get $p thread] { dict replace $n ns jabber:client }] {*}$signals]
        set encNodes [$message sealing as $enc encrypt_message $chatJid $body $inside]
        set leftOut [if {!$openpgp} {$client omemo last_left_out}]
        set profiles [if {$openpgp} {string cat v2} else {
            lmap n $encNodes {::xmpp::client::omemo::profileOf $n}}]
        set envelope [expr {"v2" in $profiles}]
        set beside [expr {"legacy" in $profiles}]

        set nodes [$self Outer $msg]
        if {$beside} { lappend nodes {*}[dict get $p replace] }
        lappend nodes {*}[$self Ciphertext $msg $encNodes]
        if {$beside} { lappend nodes {*}[dict get $p attach] }
        lappend nodes {*}[dict get $msg outside]
        if {$beside} {
            set quiet [expr {[dict getdef $msg sealed_only 0] || [$message sealedonly held [dict get $msg id]]}]
            # That it is a spoiler, without the hint.
            set spoiler [if {$quiet && [llength [dict get $p spoiler]]} {list [SpoilerNode ""]} else {dict get $p spoiler}]
            lappend nodes {*}[dict get $p reply] {*}[dict get $p thread] {*}$spoiler \
                {*}[$self ShareBeside [dict get $msg share] $quiet] {*}$signals
        }
        set stanza [$self Stanza $msg $nodes]
        # What the envelope holds beside the body, for the record: 0.3 seals
        # the body alone.
        dict create stanza $stanza record [SealedRecord $stanza $body [if {$envelope} {set inside}]] \
            leftOut $leftOut profiles [StanzaProfiles $stanza]
    }

    # The share and the timer as an envelope has them.
    method ShareInside {msg} {
        set share [dict get $msg share]
        set extra [dict get $msg extra]
        set inside {}
        if {[dict size $share] > 0} { set inside [$message shares sealed $share] }
        # A direct file's body is the share's fallback inside the
        # envelope as it is in the clear (below): a reader that has
        # the share shows its file row alone, not the words beside it.
        # An uploaded file's body inside is its aesgcm:// url, the
        # share's stand-in too: XEP-0447 §3 has the fallback marked whenever
        # there is one, else a reader honouring XEP-0428 might show the url,
        # its key with it, as a caption. Once: a sticker's
        # content brings its own (StickerFallbackWire).
        set shareFile [expr {[llength [lmap n $inside {
            if {[dict get $n tag] ne "file-sharing"} continue; set n }]] > 0}]
        set marked [expr {[llength [lmap n $extra {
            if {[dict get $n tag] ne "fallback" || [xsearch $n -get @for] ne "urn:xmpp:sfs:0"} continue
            set n }]] > 0}]
        if {[dict size $share] > 0 && ([dict getdef $share p2p 0] || $shareFile) && !$marked} {
            lappend inside [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]
        }
        # XEP-0466's timer is content too (its section 5: in the wrapper
        # when there is one), so the server does not learn it from an
        # OMEMO 2 message; the copy a 0.3 reader needs goes beside the
        # ciphertext at the write (WriteOrFail).
        set ttl [$self Timer $msg]
        if {$ttl > 0} { lappend inside [ephemeral::node $ttl] }
        return $inside
    }

    # The ciphertext and what always stands with it.
    method Ciphertext {msg encNodes} {
        set out {}
        # Legacy first, then :2, as the old stack sent a double
        # envelope; a reader picks its own (omemo.tcl FindEncrypted).
        lappend out {*}$encNodes
        lappend out {*}[$message sealing beside [dict get $msg enc] $encNodes [dict getdef $msg fallback_body ""]]
        # Whether it names somebody, for the push services, which
        # cannot look (hints-0.md §4.4). A correction names nobody
        # anew: it keeps mentions the message had, and adds none.
        if {[dict get $msg type] eq "groupchat"} {
            lappend out [content::mention_sign [expr {[dict get $msg replace_id] eq ""
                && ([dict get $msg reply_id] ne "" || [content::names_somebody [dict get $msg extra]])}]]
        }
        # XEP-0334: keep it, archive and offline storage alike.
        lappend out [j store -ns urn:xmpp:hints]
        return $out
    }

    # The share beside a 0.3 ciphertext.
    #
    # The legacy profile has no envelope, so a share's metadata would
    # never reach the peer: a voice note would arrive as a bare file. It
    # rides beside the ciphertext
    # as the pointers do -- the metadata alone: no thumbnail (its bytes
    # would be the picture in clear), no hash (a fingerprint of the
    # plaintext), and no source, since the source is the aesgcm:// body
    # the ratchet covers and a reader takes it from there (outside.tcl
    # LEGACY_OUTSIDE). The server learns the name and the size of a
    # file whose upload it already saw.
    #
    # Not as XEP-0447, though: a reader of that XEP takes any
    # <file-sharing/> as the whole story -- Dino's HTTP-file reader
    # steps aside for one, and its SFS reader, finding no source, keeps
    # nothing -- and the sourceless share meant for our own readers would
    # leave it with the body as text. So an uploaded share's metadata rides as
    # XEP-0385 SIMS (`shares simsBare`), which the legacy readers we
    # know ignore in favour of the aesgcm:// body, and our own reader
    # takes with the body as its source (ExtractSimsAttachments).
    #
    # A direct file's announcement under the legacy profile carries
    # its body alone, the text saying a file was offered: the receiver's
    # row is the one its session-initiate made, as Conversations makes
    # it, and nothing of the file stands beside the ciphertext. Only
    # the bare XEP-0358 <jinglepub/> does (no name, no size, no type:
    # the session id the initiate already showed the server), so the
    # device the session went to puts the message's ids on that row
    # rather than showing the text beside it (MergeP2pAnnouncement).
    #
    # The installation setting `legacy_file_metadata` (since 1.2.1; off
    # unless "1") chooses: off, nothing of an uploaded share stands beside
    # a legacy ciphertext, its aesgcm:// body alone, so a 0.3 reader shows
    # a file with no name and a voice note as a plain file. At "1", the
    # name, the size, the media type and a note's length go in the clear,
    # to the peer's server and into both archives. Our own server learns
    # the size and the kind, not the name, from the upload slot request
    # (upload_hidden_slot `name`). A direct file's bare <jinglepub/> names
    # no file (the session id alone) and is sent whatever the setting says.
    # QUIET (sealed_only) leaves the metadata out whatever it says.
    method ShareBeside {share {quiet 0}} {
        if {![dict size $share]} { return {} }
        if {[dict getdef $share p2p 0]} { return [list [jinglepub_node $share]] }
        if {$quiet || ![$message shares mayTell]} { return {} }
        list [$message shares simsBare $share]
    }

    # The stored row ROW ("" for none) as a MESSAGE that goes out under ENC, or
    # "" while it waits: for its link's preview, or for an encrypted sticker's
    # fallback to be up (stickercopy sends the row then). MSG's body and
    # reply fields are the ones sent.
    method row {chatJid msg dbRow encMode} {
        set body [dict get $msg body]
        set oid  [dict get $msg own_id]
        # A reply names what it answers again, and starts with its quote
        # again (replies quote, below).
        set replyId [dict getdef $msg reply_id ""]
        set replyTo [dict getdef $msg reply_to ""]
        lassign [$message DeriveAddressing $chatJid] msgType toJid _ _
        # A media row's share goes out with it: as OOB, SIMS and XEP-0447 in
        # the clear, or as XEP-0447 with its XEP-0448 key inside the OMEMO 2
        # envelope.
        set share {}
        set oobUrl ""
        set albumForm [expr {$dbRow ne ""
            && [dict getdef [dict getdef $dbRow attach ""] form ""] eq "album"}]
        set album [expr {$dbRow ne "" && ($encMode eq "" || $albumForm)
            && [llength [dict getdef $dbRow attachments {}]] > 1}]
        # A sticker's share is its own <file-sharing/> beside the
        # <sticker/> (StickerNodes, below), never an OOB or SIMS one.
        set isSticker [expr {$dbRow ne "" && [string is true -strict [dict getdef $dbRow sticker 0]]
            && [dict getdef $dbRow sticker 0]}]
        if {$dbRow ne "" && [dict exists $dbRow attachments] && !$album && !$isSticker} {
            set share [lindex [dict get $dbRow attachments] 0]
            if {[dict size $share] > 0 && [dict get $share url] eq ""} { set share {} }
        }
        # A directly sent file's words say that it was offered; the row's own
        # body is the session's name, which says nothing to anybody.
        if {[dict size $share] > 0 && [dict getdef $share p2p 0] && [dict getdef $dbRow forward ""] eq ""} {
            set body [p2p_fallback_body [dict getdef $share name ""]]
        }
        # A directly sent file has no url anyone can fetch: no OOB.
        if {[dict size $share] > 0 && $encMode eq "" && ![dict getdef $share p2p 0]} {
            set oobUrl [dict get $share url]
        }
        # A forward keeps its header across a retry: the <forwarded/> wrapper
        # and the stand-in body are rebuilt from the row, as the share is. An
        # OMEMO forward parks NOT_READY like any first send to a peer, so this
        # is the path most of them actually leave by.
        set extra {}
        set more {}
        # An album (send_album) goes out as it first did: the announcement of
        # the desktop's form (AlbumAnnouncement), its sources and caption
        # following it (SendAttachTail); an older row every share and the stand-in body over the caption.
        if {$album && $albumForm} {
            lassign [$message AlbumAnnouncement [dict get $dbRow attachments] $encMode] body extra more
        } elseif {$album} {
            lassign [$message AlbumWire [dict get $dbRow attachments] $body] body extra
        }
        # A caption names what it is attached to (XEP-0367), and says beside
        # any encryption that it needs no push (in the clear too, issue #80).
        if {$dbRow ne "" && [dict getdef $dbRow attach_to ""] ne ""} {
            dict set more attach_to [dict get $dbRow attach_to]
            if {$replyId eq "" && [dict getdef $dbRow mentions ""] eq ""} {
                dict set more outside [list [content::no_push_node caption]]
            }
        }
        if {$dbRow ne "" && [dict exists $dbRow forward] \
                && [dict get $dbRow forward] ne ""} {
            lassign [$message ForwardWire $chatJid [dict get $dbRow forward] $body $share $encMode] \
                body extra
        }
        # Not a file, a forward or a sticker: they answer by their <reply/>
        # alone, as at the first send.
        set fbEnd 0
        if {$replyId ne "" && $dbRow ne "" && !$isSticker && ![dict size $share]
                && [dict getdef $dbRow forward ""] eq ""} {
            set quote [$message replies quote $chatJid $dbRow $encMode]
            set body $quote$body
            set fbEnd [string length $quote]
        }
        # The thread the row is in goes out again with it (XEP-0201), and
        # its mentions (XEP-0372, and XEP-0513 as ResolveMentions settled
        # them at the send), which index the stored body: moved past the
        # quote.
        lassign [RowThread $dbRow] thread threadParent
        # A poll, and its close, is kept by the archives (polls.tcl send).
        if {$dbRow ne "" && [dict getdef $dbRow poll ""] ne ""} {
            dict set more outside [concat [dict getdef $more outside {}] [list [j store -ns urn:xmpp:hints]]]
        }
        # A XEP-0382 spoiler stays one.
        set more [SpoilerMore $dbRow $more]
        # A row waiting on its link preview goes when it is there
        # (sending LinkReady).
        if {[$message sending linkOf $oid] ne ""} { return "" }
        if {$dbRow ne ""} {
            lappend extra {*}[MentionNodes [dict getdef $dbRow mentions ""] $fbEnd]
            # Its XEP-0511 previews (linkpreview.tcl), as first attached, but
            # not of a link corrected away since.
            set lms [dict getdef $dbRow link_metadata ""]
            if {![catch {llength $lms}] && [llength $lms]} {
                catch {lappend extra {*}[linkmeta::nodes [linkmeta::still_in $lms [dict get $dbRow body]]]}
            }
            # A location share's <geoloc/> (send_location).
            if {[dict getdef $dbRow location ""] ne ""} {
                lappend extra [GeolocNode [dict get $dbRow location]] \
                    [content::fallback_node http://jabber.org/protocol/geoloc]
            }
            # A card, a poll: the element and its
            # fallback, again.
            lappend extra {*}[ContentNodes $dbRow]
            # A sticker's <sticker/> and share (stickers send), and the
            # fallback beside them (StickerFallbackWire): the picture's own
            # url in the clear; under OMEMO the aesgcm:// copy, uploaded
            # first (PrepareStickerFallback, which sends the row again once
            # it has answered), or the name alone when that failed.
            if {$isSticker && [llength [dict get $dbRow attachments]] > 0} {
                set stickerAtt [lindex [dict get $dbRow attachments] 0]
                lappend extra {*}[StickerNodes [dict get $dbRow sticker_pack] \
                    $stickerAtt [StickerJid $chatJid [jid bare [$client cget -jid]]]]
                if {$encMode eq ""} {
                    lassign [StickerFallbackWire $stickerAtt $body 1] body fbNodes
                    lappend extra {*}$fbNodes
                } elseif {[$message stickercopy made $oid]} {
                    lassign [StickerFallbackWire [dict replace $stickerAtt \
                        url [$message stickercopy copy $oid]] $body 0] body fbNodes
                    lappend extra {*}$fbNodes
                } else {
                    $message PrepareStickerFallback $chatJid $oid $stickerAtt
                    return ""
                }
            }
        }

        # The XEP-0439 buttons it offers (send -responses/-actions), their
        # lines after the words again (QuickWire).
        if {$dbRow ne ""} {
            set quick [RowQuick $dbRow]
            if {$quick ne ""} {
                lassign [QuickWire $body $quick] body qNodes
                lappend extra {*}$qNodes
            }
        }
        dict create chat $chatJid to $toJid type $msgType id $oid enc $encMode body $body \
            reply_id $replyId reply_to $replyTo quote_end $fbEnd share $share oob $oobUrl extra $extra \
            thread $thread thread_parent $threadParent {*}$more
    }

    # The XEP-0466 timer a wire stanza of $chatJid's goes under, 0 for none:
    # its eph_ttl where the caller names one, else the row's (a retry,
    # an upload done), else the chat's now, which a first send's row is
    # stored with (messagestore EphemeralRow).
    method Timer {msg} {
        if {[dict exists $msg eph_ttl]} { return [dict get $msg eph_ttl] }
        set chatJid [dict get $msg chat]
        set row [$store rowByOwnId $chatJid [dict get $msg id]]
        if {$row ne ""} { return [dict getdef $row eph_ttl 0] }
        if {![$client has ephemeral] || [catch {$client ephemeral timerOf $chatJid} t]} {
            return 0
        }
        return $t
    }

    # {receipt markers}: whether a message to $chatJid asks for an XEP-0184
    # receipt and XEP-0333 markers. A bare JID's contact is asked both, as
    # any of its devices may answer. A full JID -- a room's private chat
    # (room@service/nick), or one resource -- is asked each only where its
    # caps list the feature, or while they are unknown (no caps, a ver not
    # resolved): XEP-0184 §5.2 and XEP-0333 §3 have the sender find out
    # first and ask nothing of an entity without it.
    method SignalsAsked {chatJid} {
        set res [jid resource $chatJid]
        if {$res eq ""} { return {1 1} }
        set bare [jid bare $chatJid]
        set feats unknown
        if {[$message strangers knowsRoom $bare]} {
            if {[catch {$client muc OccupantFeatures $bare $res} feats]} { set feats unknown }
        } elseif {![catch {$client presence resources -jid $bare} rs] && [dict exists $rs $res]} {
            set info [dict get $rs $res client]
            if {$info ne ""} { set feats [list known [dict get $info features]] }
        }
        if {[lindex $feats 0] ne "known"} { return {1 1} }
        set f [lindex $feats 1]
        list [expr {"urn:xmpp:receipts" in $f}] [expr {"urn:xmpp:chat-markers:0" in $f}]
    }

    # What `extra` may not bring into BuildMessageStanza: a ciphertext, an
    # SCE envelope or an
    # XEP-0380 hint, which are the encryption's own and would make one
    # message carry a second, or a plaintext one pass for sealed; and the
    # XEP-0334 hints, which are the server's and this builder's to set -- a
    # <no-store/> would keep an encrypted message out of the archive and
    # offline storage, and inside an envelope no server reads it anyway.
    # Top-level nodes only: a <forwarded/> wrapper's inner message is the
    # original's, whatever it carried.
    proc ForeignExtra {extra} {
        foreach node $extra {
            set tag [dict get $node tag]
            set ns [dict get $node ns]
            if {$tag eq "encrypted"
                    || ($tag eq "envelope" && $ns eq "urn:xmpp:sce:1")
                    || ($tag eq "encryption" && $ns eq "urn:xmpp:eme:0")
                    || $ns eq "urn:xmpp:hints"} {
                return "<$tag xmlns='$ns'/>"
            }
        }
        return ""
    }

    # The readable record of an OMEMO wire stanza: the stanza with its
    # ciphertext opened, as a reader of it has it -- the body and, when an
    # OMEMO 2 element went out, the nodes its envelope sealed ($sealed) in
    # place of the <encrypted/> elements, and XEP-0384's fallback <body/>
    # left out; everything that went beside the ciphertext as it went (the
    # XEP-0380 marker, the hints, a 0.3 reader's pointers and share
    # metadata). The decrypted-equivalent of the wire, as an incoming
    # message's record is (omemo.tcl SynthesisePlain).
    proc SealedRecord {stanza body sealed} {
        set kids {}
        set opened 0
        foreach c [dict get $stanza children] {
            switch -- [dict get $c tag] {
                encrypted - openpgp {
                    if {!$opened} {
                        # The stanza's own <body/>, in its namespace as the
                        # cleartext build wrote it: hosts read it as <body>.
                        lappend kids [j body -body $body] {*}$sealed
                        set opened 1
                    }
                }
                body {}
                default { lappend kids $c }
            }
        }
        dict set stanza children $kids
        return $stanza
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_compose { namespace path [list ::tacky_message {*}[namespace path]] }
